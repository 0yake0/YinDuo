import AVFoundation
import AudioToolbox
import os

// 汽水音效内核（Packages/QishuiTuner）不随开源源码发布，是可选依赖：
// 有这个包（project.qishui.yml 被启用）时编进真正的内核；没有时下面的直通版顶上，汽水音效自动关闭，其余照常。
#if canImport(CQishuiTuner)
import CQishuiTuner

/// 把汽水音效内核（QishuiTuner，汽水自己的 byte_audio_tuner）包成进程内 AUv3，插进 AVAudioEngine。
/// - 换音效在主线程做（载入 JSON + prepare），渲染线程只 tryLock，拿不到锁的那一块直通，不阻塞音频。
/// - 内核按 128 帧对齐处理，固定 128 帧（约 3ms）延迟，输出与汽水原版逐采样一致。
enum QishuiTunerNode {
    /// 这个包里带没带汽水音效内核。
    static let isAvailable = true

    static let description = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x7173_746E /* qstn */,
        componentManufacturer: 0x5944_6F6F /* YDoo */, componentFlags: 0, componentFlagsMask: 0)

    private static let registered: Bool = {
        AUAudioUnit.registerSubclass(QishuiTunerUnit.self, as: description, name: "YinDuo: QishuiTuner", version: 1)
        return true
    }()

    static func make() -> AVAudioUnitEffect {
        _ = registered
        return AVAudioUnitEffect(audioComponentDescription: description)
    }

    static func unit(_ node: AVAudioUnitEffect) -> QishuiTunerUnit? { node.auAudioUnit as? QishuiTunerUnit }
}

final class QishuiTunerUnit: AUAudioUnit, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let tuner: OpaquePointer?
        var active = false
        var json: String?
        var sampleRate = 44_100
        var channels = 2
        var scratch: UnsafeMutablePointer<Float>?
        var scratchFrames = 0
        var needsReset = false

        init() { tuner = qs_tuner_new() }
        deinit {
            if let tuner { qs_tuner_free(tuner) }
            scratch?.deallocate()
        }
    }

    private let state = State()
    private let lock = OSAllocatedUnfairLock()
    private var inputs: AUAudioUnitBusArray!
    private var outputs: AUAudioUnitBusArray!

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: format)])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var canProcessInPlace: Bool { true }
    override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let format = outputs[0].format
        let frames = Int(maximumFramesToRender)
        lock.withLock {
            state.sampleRate = Int(format.sampleRate)
            state.channels = Int(min(8, max(1, format.channelCount)))
            state.scratch?.deallocate()
            state.scratch = .allocate(capacity: frames * state.channels)
            state.scratchFrames = frames
            reloadLocked()
        }
    }

    /// 换音效（主线程）。nil = 关闭，直通原声。
    func setConfig(_ json: String?) {
        lock.withLock {
            guard json != state.json else { return }
            state.json = json
            reloadLocked()
        }
    }

    /// 跳转 / 换歌时清掉内核里的尾音和对齐缓冲。
    func flush() {
        lock.withLock { state.needsReset = true }
    }

    override func reset() { flush(); super.reset() }

    private func reloadLocked() {
        state.active = false
        guard let tuner = state.tuner, let json = state.json, qs_tuner_is_broken(tuner) == 0 else { return }
        let ok = json.withCString { qs_tuner_load(tuner, $0) } == 0
            && qs_tuner_prepare(tuner, Int32(state.sampleRate), Int32(state.channels)) == 0
        qs_tuner_reset_stream(tuner)
        state.active = ok
        if !ok { NSLog("YD tuner load failed") }
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let state = self.state
        let lock = self.lock
        return { _, timestamp, frames, _, output, _, pull in
            guard let pull else { return kAudioUnitErr_NoConnection }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, timestamp, frames, 0, output)
            guard status == noErr else { return status }
            _ = lock.withLockIfAvailable {
                guard state.active, let tuner = state.tuner, let scratch = state.scratch,
                      Int(frames) <= state.scratchFrames else { return }
                if state.needsReset { qs_tuner_reset_stream(tuner); state.needsReset = false }
                let list = UnsafeMutableAudioBufferListPointer(output)
                let ch = min(state.channels, list.count)
                let n = Int(frames)
                guard ch > 0 else { return }
                // 渲染线程不分配堆内存：声道指针放栈上
                withUnsafeTemporaryAllocation(of: UnsafeMutablePointer<Float>.self, capacity: ch) { planes in
                    for c in 0..<ch {
                        guard let p = list[c].mData?.assumingMemoryBound(to: Float.self) else { return }
                        planes[c] = p
                    }
                    for i in 0..<n { for c in 0..<ch { scratch[i * ch + c] = planes[c][i] } }
                    guard qs_tuner_process_stream(tuner, scratch, Int32(n), Int32(ch)) == 0 else { return }
                    for i in 0..<n { for c in 0..<ch { planes[c][i] = scratch[i * ch + c] } }
                }
            }
            return noErr
        }
    }
}

#else

/// 没带汽水音效内核：挂一个混音节点直通原声，套音效 / 清尾音都是空操作。
enum QishuiTunerNode {
    static let isAvailable = false
    static func make() -> AVAudioMixerNode { AVAudioMixerNode() }
    static func unit(_ node: AVAudioNode) -> QishuiTunerUnit? { nil }
}

final class QishuiTunerUnit {
    func setConfig(_ json: String?) {}
    func flush() {}
}

#endif
