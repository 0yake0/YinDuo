import AVFoundation
import AudioToolbox
import os

/// 切歌过渡用的逐采样增益节点（进程内 AUv3），每个播放槽一个，接在 AVAudioPlayerNode 后面。
/// - 为什么不用 AVAudioPlayerNode.volume：那个只在每个渲染块（~10ms）开头取一次，定时器去拧会有台阶声；
///   这里每个采样点按 FadeRamp（等功率曲线）算增益，没有台阶。
/// - 主线程只投一条「从当前增益走到 X，用 N 帧」的指令；渲染线程 tryLock 取指令，拿不到这块照旧，不阻塞音频。
/// - 纯直通（增益 1、没在走坡）时整块跳过，不多花一次乘法。
enum CrossfadeFaderNode {
    static let description = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x7866_6472 /* xfdr */,
        componentManufacturer: 0x5944_6F6F /* YDoo */, componentFlags: 0, componentFlagsMask: 0)

    private static let registered: Bool = {
        AUAudioUnit.registerSubclass(CrossfadeFaderUnit.self, as: description, name: "YinDuo: CrossfadeFader", version: 1)
        return true
    }()

    static func make() -> AVAudioUnitEffect {
        _ = registered
        return AVAudioUnitEffect(audioComponentDescription: description)
    }

    static func unit(_ node: AVAudioUnitEffect) -> CrossfadeFaderUnit? { node.auAudioUnit as? CrossfadeFaderUnit }
}

final class CrossfadeFaderUnit: AUAudioUnit, @unchecked Sendable {
    private struct Command { var from: Float?; var to: Float; var frames: Int }

    private final class State: @unchecked Sendable {
        var pending: Command?          // 主线程写、渲染线程取（都在锁里）
        var ramp = FadeRamp(gain: 1)   // 只有渲染线程碰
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

    /// 输出采样率（换算秒 → 帧）。
    var sampleRate: Double { outputs[0].format.sampleRate }

    /// 从当前增益（或 from）在 seconds 秒内按等功率曲线走到 target。seconds = 0 = 下一块立刻到位。
    func ramp(to target: Float, seconds: Double, from: Float? = nil) {
        let frames = Int((max(0, seconds) * sampleRate).rounded())
        lock.withLock { state.pending = Command(from: from, to: target, frames: frames) }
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
                if let c = state.pending {
                    state.ramp.start(from: c.from, to: c.to, frames: c.frames)
                    state.pending = nil
                }
            }
            let list = UnsafeMutableAudioBufferListPointer(output)
            let ch = min(8, list.count)
            guard ch > 0, state.ramp.isRamping || state.ramp.gain != 1 else { return noErr }
            withUnsafeTemporaryAllocation(of: UnsafeMutablePointer<Float>.self, capacity: ch) { planes in
                for c in 0..<ch {
                    guard let p = list[c].mData?.assumingMemoryBound(to: Float.self) else { return }
                    planes[c] = p
                }
                state.ramp.apply(planes, frames: Int(frames))
            }
            return noErr
        }
    }
}
