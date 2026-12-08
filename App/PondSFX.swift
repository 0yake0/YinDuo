import AVFoundation
import PondKit
import SwiftUI

/// 鱼池水声：字入水 / 手指点水 / 划水 / 鱼吃字。
///
/// - 声音是 Freesound CC0 真实录音（App/Resources/Sounds/*.caf，来源见 CREDITS.txt），启动后首次用到才预加载成 AVAudioPCMBuffer，
///   由 AVAudioPlayerNode 播放（PondSFXRig.swift）。入水用 ±2 半音的几个版本轮换，大字用低一档的版本。
/// - 独立的 AVAudioEngine：不进 EffectPlayer 的链路，不受均衡器 / 汽水音效影响，也不改音频会话
///   （会话由 SongPlayer 设为 .playback，两个 engine 在进程内自然混音；不放歌时会话同样是激活的，所以点水照样有声，
///   静音键也和音乐一致按 .playback 走）。
/// - 引擎按需启动、静下来 2 秒后自动停，不白耗电。
/// - 入水声限流：40ms 内的字合并成一个更厚的声，同时最多 3 个声部（PondSFXLimiter）。
/// - 划水：手指在水里动时循环播放，音量随手指速度，抬手 0.4s 淡出（PondSwishEnvelope）。
/// - 五个槽位（入水 / 点水 / 划水 / 鱼吃字 / 环境底声）各有一组候选声音，设置 → 鱼池 →「水声」里选，存 UserDefaults，切换即时生效（PondSFXSlot / PondSFXSelection）。
@MainActor
final class PondSFX {
    static let shared = PondSFX()

    // 设置键（PondPicker 用 @AppStorage 写同样的键）
    static let enabledKey = "pondSFX"
    static let impactKey = "pondSFXImpact"
    static let touchKey = "pondSFXTouch"
    static let volumeKey = "pondSFXVolume"
    static let defaultVolume = 0.5

    /// 0 = 正常，1 = 睡眠：更轻更闷。以后睡眠模式直接改这个值。
    var softness: Float = 0 { didSet { applyMix() } }

    private var rig: PondSFXRig?
    private var limiter = PondSFXLimiter()
    private var rng = PondSFXRandom(seed: UInt64(Date().timeIntervalSince1970 * 1000))
    private var flushScheduled = false
    private var idleTicks = 0
    private var idleTimer: Timer?
    private var swishTimer: Timer?
    private var lastDrip: Double = 0
    private var lastEat: Double = 0
    private var lastSplash: Int?

    private var on = true, impactOn = true, touchOn = true
    private var volume: Float = Float(PondSFX.defaultVolume)
    private var ambVolume: Float = Float(PondSFXCatalog.defaultAmbienceVolume)
    private var selection = PondSFXSelection()
    private var auditionTimer: Timer?
    /// App 在前台。进后台就停环境底声（划水 / 点水本来就只在手指碰池子时响）。
    var appActive = true { didSet { if appActive != oldValue { applyAmbience() } } }

    private init() {
        readSettings()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSettings() }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let t = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if t == .ended { MainActor.assumeIsolated { self?.restartIfNeeded() } }
        }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let rig = self.rig, n.object as AnyObject? === rig.notificationObject else { return }
                self.restartIfNeeded()
            }
        }
    }

    /// 在 PondController.onEvent 里调。
    func handle(_ e: PondEvent) {
        guard on else { return }
        switch e {
        case let .glyphImpact(x, size):
            guard impactOn else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if let v = limiter.submit(x: x, size: size, now: now) { play(v) }
            scheduleFlush()
        case let .touch(x, strength):
            guard touchOn else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDrip > 0.07, let r = prepare() else { return }
            lastDrip = now
            let names = selection.touchNames
            r.trigger(names[variant() % names.count], x: x, gain: 0.6 + 0.4 * strength)
            ensureRunning()
        case let .drag(x, speed):
            guard touchOn, let r = prepare() else { return }
            r.drag(speed: speed, x: x)    // 一碰就起播循环
            startSwishTimer()
            ensureRunning()
        case let .eat(x):
            guard impactOn else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastEat > 0.15, let r = prepare() else { return }
            lastEat = now
            let names = selection.eatNames
            r.trigger(names[variant() % names.count], x: x, gain: 0.5)
            ensureRunning()
        }
    }

    // MARK: 内部

    private func play(_ v: PondSFXLimiter.Voice) {
        guard let r = prepare() else { return }
        let i = PondSFXBank.splashIndex(size: v.size, roll: rng.unit(), last: lastSplash)
        lastSplash = i
        // 一个窗口里合并了多个字：低一档更厚重，音量加一点
        let names = selection.splashNames
        r.trigger(names[v.layers == 2 ? min(i + 1, names.count - 1) : i], x: v.x, gain: v.gainBoost)
        ensureRunning()
    }

    private func scheduleFlush() {
        guard !flushScheduled, let due = limiter.dueAt else { return }
        flushScheduled = true
        let delay = max(0.001, due - ProcessInfo.processInfo.systemUptime) + 0.002
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            if let v = self.limiter.flush(now: ProcessInfo.processInfo.systemUptime) { self.play(v) }
            if self.limiter.dueAt != nil { self.scheduleFlush() }
        }
    }

    private func variant() -> Int { Int(abs(rng.next()) * 1000) }

    /// 首次用到才加载录音、接 engine（启动不拖慢）。
    private func prepare() -> PondSFXRig? {
        if let rig { return rig }
        let r = PondSFXRig()
        rig = r
        r.preload(selection.allNames)
        r.setSwish(selection.swishName)
        applyMix()
        applyAmbience()
        return r
    }

    private func ensureRunning() {
        idleTicks = 0
        _ = rig?.ensureRunning()
        if idleTimer == nil {
            idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.idleCheck() }
            }
        }
    }

    /// 划水音量包络 60Hz 推进；水流淡干净后自己停。
    private func startSwishTimer() {
        guard swishTimer == nil else { return }
        swishTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let r = self.rig else { t.invalidate(); return }
                r.tick()
                if !r.dragBusy { t.invalidate(); self.swishTimer = nil }
            }
        }
    }

    private func idleCheck() {
        guard let r = rig else { return }
        if r.isActive { idleTicks = 0; return }
        idleTicks += 1
        if idleTicks >= 2 {
            r.stop()
            idleTimer?.invalidate(); idleTimer = nil
        }
    }

    private func restartIfNeeded() {
        guard let r = rig, !r.engineIsRunning, r.isActive else { return }
        ensureRunning()
        r.syncAmbience()    // 引擎重启后排队内容作废，底声要重新排
    }

    private func readSettings() {
        let d = UserDefaults.standard
        on = d.object(forKey: Self.enabledKey) as? Bool ?? true
        impactOn = d.object(forKey: Self.impactKey) as? Bool ?? false
        touchOn = d.object(forKey: Self.touchKey) as? Bool ?? true
        volume = Float(d.object(forKey: Self.volumeKey) as? Double ?? Self.defaultVolume)
        ambVolume = Float(d.object(forKey: PondSFXCatalog.ambienceVolumeKey) as? Double ?? PondSFXCatalog.defaultAmbienceVolume)
        let sel = PondSFXSelection(defaults: d)
        if sel != selection {
            selection = sel
            if let r = rig {    // 切换即时生效：新素材先读好，划水在途就无缝换，底声按新选择起停
                r.preload(sel.allNames)
                r.setSwish(sel.swishName)
            }
        }
        applyMix()
        applyAmbience()
    }

    private func applyMix() {
        rig?.configure(masterGain: PondSFXMix.masterGain(volume: volume, softness: softness), softness: softness,
                       ambienceGain: PondSFXMix.masterGain(volume: ambVolume, softness: softness))
    }

    /// 底声：总开关开着、App 在前台、选了一个声音才播。
    private func applyAmbience() {
        guard let r = rig ?? (on && appActive && selection.ambienceName != nil ? prepare() : nil) else { return }
        r.setAmbience(on && appActive ? selection.ambienceName : nil)
        if r.ambiencePlaying != nil { ensureRunning() }
    }

    // MARK: 试听（设置里点选一个选项时立刻听一次）

    /// 试听某槽位的某个选项（还没写进 UserDefaults 也行）。入水 / 点水 / 吃字各响一声；划水循环 1.5 秒；底声就是真的起播（选了就一直响，选「关」就停）。
    func audition(_ slot: PondSFXSlot, id: String) {
        guard on, let r = prepare() else { return }
        var sel = selection
        switch slot {
        case .impact: sel.impact = id
        case .touch: sel.touch = id
        case .swish: sel.swish = id
        case .eat: sel.eat = id
        case .ambience: sel.ambience = id
        }
        r.preload(sel.allNames)
        switch slot {
        case .impact:
            r.trigger(sel.splashNames[1], x: 0.5, gain: 1)
        case .touch:
            r.trigger(sel.touchNames[1], x: 0.5, gain: 0.9)
        case .eat:
            // 吃字很短很轻：连着两声听得清
            r.trigger(sel.eatNames[0], x: 0.4, gain: 0.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, let r = self.rig else { return }
                r.trigger(sel.eatNames[1], x: 0.6, gain: 0.5); self.ensureRunning()
            }
        case .swish:
            r.setSwish(sel.swishName)
            auditionSwish(r)
        case .ambience:
            r.setAmbience(sel.ambienceName)
        }
        ensureRunning()
    }

    /// 划水试听：像手指在水里匀速划 1.5 秒，然后抬手 0.4s 淡出。
    private func auditionSwish(_ r: PondSFXRig) {
        auditionTimer?.invalidate()
        let start = ProcessInfo.processInfo.systemUptime
        r.drag(speed: 0.9, x: 0.5)
        startSwishTimer()
        auditionTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                let el = ProcessInfo.processInfo.systemUptime - start
                guard let self, el < 1.5, let r = self.rig else { t.invalidate(); self?.auditionTimer = nil; return }
                r.drag(speed: 0.9 + 0.4 * Float(sin(el * 4)), x: 0.3 + 0.4 * Float(el / 1.5))
                self.startSwishTimer()
            }
        }
    }
}
