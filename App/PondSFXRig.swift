import AVFoundation
import Foundation

/// 鱼池水声的播放台：真实录音（预加载成 AVAudioPCMBuffer）→ AVAudioPlayerNode 池 → 总音量 → 睡眠低通 → 输出。
///
/// - 实时模式：自己的 AVAudioEngine，不进 EffectPlayer 链路。
/// - 离线模式（`offline: true`）：同一套节点图走 manual rendering，测试脚本用它导出试听；和真机是同一份混音。
/// - 入水 / 点水 / 吃字是「一发即走」的短声，6 个 player 轮流用，满了顶掉最老的；划水是 1 个循环 player，音量随手指速度。
/// 线程：只在主线程用（PondSFX 是 @MainActor）。
final class PondSFXRig {
    private let engine = AVAudioEngine()
    private let sum = AVAudioMixerNode()
    private let lowpass = AVAudioUnitEQ(numberOfBands: 1)
    private var voices: [AVAudioPlayerNode] = []
    private var busyUntil: [Double] = []
    private let swishPlayer = AVAudioPlayerNode()
    private let ambPlayer = AVAudioPlayerNode()
    private let ambMix = AVAudioMixerNode()      // 环境底声自己的音量（不跟入水/点水的总音量走），再和 sum 汇到 post，一起过睡眠低通
    private let post = AVAudioMixerNode()
    private let soundsDir: URL?
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private(set) var swishName = PondSFXCatalog.swishName(swish: PondSFXSlot.swish.defaultID)
    private var ambDesired: String?
    private var ambPlaying: String?
    private var ambFadeGen = 0
    private var envelope = PondSwishEnvelope()
    private var swishRunning = false
    private var lastTick: Double?
    private let offline: Bool
    private let voiceCount = 6

    /// 时间源（秒）。离线渲染时由测试脚本换成模拟时钟。
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    private(set) var loadFailures: [String] = []

    var engineIsRunning: Bool { engine.isRunning }
    var notificationObject: AnyObject { engine }

    /// - Parameter soundsDir: 放 .caf 的目录；nil = App bundle。素材按名字首次用到才读（设置里素材很多，不一次全读进内存）。
    init(soundsDir: URL? = nil, offline: Bool = false) {
        self.offline = offline
        self.soundsDir = soundsDir
        let mono = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        engine.attach(sum); engine.attach(post); engine.attach(lowpass); engine.attach(swishPlayer); engine.attach(ambPlayer); engine.attach(ambMix)
        for _ in 0..<voiceCount {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: sum, format: mono)
            voices.append(p)
            busyUntil.append(0)
        }
        engine.connect(swishPlayer, to: sum, format: mono)
        engine.connect(ambPlayer, to: ambMix, format: mono)
        engine.connect(sum, to: post, format: nil)
        engine.connect(ambMix, to: post, format: nil)
        engine.connect(post, to: lowpass, format: nil)
        engine.connect(lowpass, to: engine.mainMixerNode, format: nil)
        let band = lowpass.bands[0]
        band.filterType = .lowPass
        band.frequency = 20000
        band.bandwidth = 0.7
        band.bypass = true
        swishPlayer.volume = 0
        ambMix.outputVolume = 0
        if offline {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
            try? engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
        }
    }

    // MARK: 素材

    /// 取一段素材（没读过就现读）。读失败记进 loadFailures。
    @discardableResult
    func buffer(_ name: String) -> AVAudioPCMBuffer? {
        if let b = buffers[name] { return b }
        let url = soundsDir.map { $0.appendingPathComponent(name + ".caf") } ?? Bundle.main.url(forResource: name, withExtension: "caf")
        guard let url, let file = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil else {
            if !loadFailures.contains(name) { loadFailures.append(name) }
            return nil
        }
        buffers[name] = buf
        return buf
    }

    /// 切换选项时先把要用的素材读好。
    func preload(_ names: [String]) { names.forEach { buffer($0) } }

    /// 换划水素材。正在划就无缝切到新素材（不停播放器，只换排队的循环）。
    func setSwish(_ name: String) {
        guard name != swishName else { return }
        swishName = name
        guard swishRunning, let buf = buffer(name) else { return }
        swishPlayer.stop()
        swishPlayer.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
        swishPlayer.play()
    }

    // MARK: 引擎

    /// 实时模式：激活会话并启动引擎（会话由 SongPlayer 设为 .playback，这里只保证激活）。离线模式：只启动一次。
    @discardableResult
    func ensureRunning() -> Bool {
        if engine.isRunning { return true }
        #if os(iOS)
        if !offline { try? AVAudioSession.sharedInstance().setActive(true) }
        #endif
        // 引擎（重新）启动 = 所有 player 的排队内容都作废了（被系统打断 / 路由变化后），划水循环要重新排
        swishPlayer.stop(); swishRunning = false
        ambPlayer.stop(); ambPlaying = nil
        voices.forEach { $0.stop() }
        busyUntil = busyUntil.map { _ in 0 }
        engine.prepare()
        do { try engine.start() } catch { return false }
        return true
    }

    /// 停引擎并让所有 player 回到初始状态（下次触发时重新 play）。
    func stop() {
        voices.forEach { $0.stop() }
        swishPlayer.stop()
        swishRunning = false
        ambPlayer.stop(); ambPlaying = nil
        envelope = PondSwishEnvelope()
        lastTick = nil
        engine.stop()
    }

    /// 还有声音在响。引擎据此决定要不要停。
    var isActive: Bool {
        let now = clock()
        return busyUntil.contains { $0 > now } || swishRunning || ambPlaying != nil
    }

    func configure(masterGain: Float, softness: Float, ambienceGain: Float? = nil) {
        sum.outputVolume = masterGain
        ambMix.outputVolume = ambienceGain ?? PondSFXMix.masterGain(volume: Float(PondSFXCatalog.defaultAmbienceVolume), softness: softness)
        let band = lowpass.bands[0]
        band.bypass = softness < 0.01
        band.frequency = PondSFXMix.softnessCutoff(softness)
    }

    // MARK: 触发

    /// 播一声短音效。x 0…1 = 声像；gain 0…1.3。
    func trigger(_ name: String, x: Float, gain: Float) {
        guard let buf = buffer(name), ensureRunning() else { return }
        let now = clock()
        var idx = busyUntil.firstIndex { $0 <= now }
        if idx == nil { idx = busyUntil.indices.min { busyUntil[$0] < busyUntil[$1] } }   // 满了顶掉最老的
        guard let i = idx else { return }
        let p = voices[i]
        if p.isPlaying && busyUntil[i] > now { p.stop() }
        p.volume = gain
        p.pan = PondSFXMix.panValue(x)
        p.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        if !p.isPlaying { p.play() }
        busyUntil[i] = now + Double(buf.frameLength) / buf.format.sampleRate
    }

    // MARK: 划水

    /// 手指在水里划动（每个 drag 事件调一次）。一接触就起播循环（零延迟、不判定点一下还是连续滑），音量随速度，抬手 0.4s 淡出。
    func drag(speed: Float, x: Float) {
        guard let buf = buffer(swishName), ensureRunning() else { return }
        let now = clock()
        envelope.drag(speed: speed, now: now)
        swishPlayer.pan = PondSFXMix.panValue(x)
        if !swishRunning {
            swishRunning = true
            lastTick = now
            swishPlayer.volume = envelope.level   // 起播前先把音量定在起始值，避免第一帧是 0 或上一次的残值
            swishPlayer.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
            swishPlayer.play()
        }
    }

    /// 推进划水音量；实时模式由 PondSFX 的 60Hz 定时器调，离线模式由渲染循环调。抬手 0.4s 淡出后停播放器。
    func tick() {
        guard swishRunning else { return }
        let now = clock()
        let dt = now - (lastTick ?? now)
        lastTick = now
        let v = envelope.tick(now: now, dt: dt)
        swishPlayer.volume = v
        if envelope.isIdle(now: now) {
            swishPlayer.stop()
            swishRunning = false
        }
    }

    /// 水流还没淡干净；定时器据此决定要不要继续跑。
    var dragBusy: Bool { swishRunning }

    var swishLevel: Float { envelope.level }

    // MARK: 环境底声

    /// 设定想要的底声（nil = 关）。真正起播 / 停播由 syncAmbience 做（可重复调，幂等）。
    func setAmbience(_ name: String?) {
        guard name != ambDesired else { return }
        ambDesired = name
        syncAmbience()
    }

    /// 让播放器和 ambDesired 一致：该响没响就起，不该响就淡出停。引擎被系统重启后也调一次就能接上。
    func syncAmbience() {
        ambFadeGen += 1
        let gen = ambFadeGen
        if let want = ambDesired, let buf = buffer(want) {
            guard ensureRunning() else { return }
            if ambPlaying == want && ambPlayer.isPlaying { ambPlayer.volume = 1; return }
            ambPlayer.stop()
            ambPlayer.volume = offline ? 1 : 0
            ambPlayer.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
            ambPlayer.play()
            ambPlaying = want
            if !offline { fadeAmb(to: 1, seconds: 1.0, gen: gen) }
        } else if ambPlaying != nil {
            if offline || !engine.isRunning { ambPlayer.stop(); ambPlaying = nil; return }
            fadeAmb(to: 0, seconds: 0.5, gen: gen) { [weak self] in
                guard let self, self.ambFadeGen == gen else { return }
                self.ambPlayer.stop(); self.ambPlaying = nil
            }
        }
    }

    private func fadeAmb(to target: Float, seconds: Double, gen: Int, done: (() -> Void)? = nil) {
        let from = ambPlayer.volume
        let steps = max(1, Int(seconds * 30))
        var i = 0
        Timer.scheduledTimer(withTimeInterval: seconds / Double(steps), repeats: true) { [weak self] t in
            guard let self, self.ambFadeGen == gen else { t.invalidate(); return }
            i += 1
            self.ambPlayer.volume = from + (target - from) * Float(i) / Float(steps)
            if i >= steps { t.invalidate(); done?() }
        }
    }

    var ambiencePlaying: String? { ambPlaying }

    // MARK: 离线渲染

    /// 渲染 frames 帧（≤4096），返回左右声道。仅离线模式。
    func renderOffline(frames: Int) -> (l: [Float], r: [Float]) {
        guard offline, let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frames)) else { return ([], []) }
        _ = ensureRunning()
        guard (try? engine.renderOffline(AVAudioFrameCount(frames), to: buf)) != nil, let ch = buf.floatChannelData else { return ([], []) }
        let n = Int(buf.frameLength)
        return (Array(UnsafeBufferPointer(start: ch[0], count: n)), Array(UnsafeBufferPointer(start: ch[1], count: n)))
    }
}

/// 16-bit PCM 立体声 wav（测试导出用）。
enum PondSFXWav {
    static func stereo(_ l: [Float], _ r: [Float], sampleRate: Int = 44100) -> Data {
        let n = min(l.count, r.count)
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 4)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(2); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 4)); u16(4); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 4))
        for i in 0..<n {
            for v in [l[i], r[i]] { u16(UInt16(bitPattern: Int16(max(-1, min(1, v)) * 32767))) }
        }
        return d
    }
}
