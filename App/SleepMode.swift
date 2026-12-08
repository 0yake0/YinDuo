import Foundation
import Observation
import PondKit
import UIKit

// MARK: - 睡眠定时核心（纯逻辑，scripts/test-sleep-mode.sh 摘出来单测，别引 UIKit）

/// 睡眠定时：15/30/45/60/90 分钟、放完这首、不定时。rawValue = 分钟数（放完这首 = -1，不定时 = 0）。
enum SleepTimerChoice: Int, CaseIterable, Identifiable {
    case m15 = 15, m30 = 30, m45 = 45, m60 = 60, m90 = 90, endOfSong = -1, none = 0
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .endOfSong: return "放完这首"
        case .none: return "不定时"
        default: return "\(rawValue) 分钟"
        }
    }
    var short: String {
        switch self {
        case .endOfSong: return "这首完"
        case .none: return "不定时"
        default: return "\(rawValue)′"
        }
    }
}

/// 定时到点的流程：照常放 → 最后 3 分钟音乐慢慢淡到 0 → 暂停 → 鱼池 30 秒慢慢暗成全黑 → 交还系统息屏。
struct SleepClock {
    enum Phase: Equatable { case running, fading, dimming, done }

    struct Output: Equatable {
        /// 音乐音量系数 0…1（乘在播放节点上）。
        var gain: Float
        /// 画面亮度系数 0…1（乘在睡眠亮度上；dimming 阶段逐渐到 0）。
        var light: Double
        var phase: Phase
        /// 离音乐停还有几秒；不定时 = nil。
        var remaining: Double?
        /// 这一拍要暂停音乐（只发一次）。
        var pauseNow = false
        /// 这一拍要交还系统息屏（只发一次）。
        var releaseNow = false
    }

    /// 定时：最后 3 分钟淡出（定时比 3 分钟短就整段淡）。
    static let musicFade: Double = 180
    /// 放完这首：只在最后 12 秒淡（一首歌就几分钟，淡 3 分钟等于整首都在变小）。
    static let songFade: Double = 12
    /// 放完这首：剩这么多秒就算到点（赶在歌放完自动切下一首之前停）。
    static let songStopLead: Double = 0.4
    /// 音乐停后鱼池暗成全黑用的时间。
    static let dimTime: Double = 30

    let choice: SleepTimerChoice
    private(set) var deadline: Double?
    private(set) var stoppedAt: Double?
    private(set) var phase: Phase = .running
    private var lastSongLeft: Double?

    init(choice: SleepTimerChoice, now: Double) {
        self.choice = choice
        if choice.rawValue > 0 { deadline = now + Double(choice.rawValue) * 60 }
    }

    var fadeLength: Double {
        switch choice {
        case .endOfSong: return Self.songFade
        case .none: return 0
        default: return min(Self.musicFade, Double(choice.rawValue) * 60)
        }
    }

    /// 音量曲线：x = 剩余/淡出时长（1→0）。平方：听感上近似匀速变小，末尾不会突然没声。
    static func gain(_ x: Double) -> Float { Float(max(0, min(1, x)) * max(0, min(1, x))) }

    /// 每拍调用。songLeft = 当前这首还剩几秒（没在放 / 不知道 = nil）。
    mutating func tick(now: Double, songLeft: Double?) -> Output {
        if let stoppedAt {
            let since = now - stoppedAt
            let x = max(0, 1 - since / Self.dimTime)
            let light = x * x * (3 - 2 * x)          // smoothstep：开始和结尾都很缓，不会一下黑
            var out = Output(gain: 0, light: light, phase: phase, remaining: 0)
            if since >= Self.dimTime && phase != .done {
                phase = .done
                out.phase = .done
                out.releaseNow = true
            }
            return out
        }
        if choice == .endOfSong {
            if let left = songLeft {
                // 歌已经切到下一首（剩余时间猛地变长）= 上一首放完了，也算到点
                if let last = lastSongLeft, last < Self.songFade, left > last + 5 {
                    deadline = now
                } else {
                    deadline = now + max(0, left - Self.songStopLead)
                }
                lastSongLeft = left
            } else if let last = lastSongLeft {
                // 暂停中：歌不走，倒计时也冻住（停在暂停前那一刻的剩余）
                deadline = now + max(0, last - Self.songStopLead)
            }
        }
        guard let deadline else { return Output(gain: 1, light: 1, phase: .running, remaining: nil) }
        let left = deadline - now
        if left <= 0 {
            stoppedAt = now
            phase = .dimming
            return Output(gain: 0, light: 1, phase: .dimming, remaining: 0, pauseNow: true)
        }
        let fade = fadeLength
        if left > fade {
            phase = .running
            return Output(gain: 1, light: 1, phase: .running, remaining: left)
        }
        phase = .fading
        return Output(gain: Self.gain(left / fade), light: 1, phase: .fading, remaining: left)
    }

    /// 「一晚」的键：凌晨 5 点前算前一天晚上。
    static func nightKey(_ date: Date, calendar: Calendar = .current) -> String {
        let d = date.addingTimeInterval(-5 * 3600)
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 夜晚时段收在次日 05:00（分钟数）。
    static let nightEndMinute = 5 * 60
    /// 「夜晚模式开始时间」默认 23:00（分钟数）。
    static let defaultStartMinute = 23 * 60

    /// 当前是否在夜晚时段 [开始时间, 05:00)：开始时间在 05:00 及以后 → 跨午夜到次日 05:00；
    /// 开始时间在凌晨（00:00–04:59）→ 当天开始到当天 05:00。分钟数超界先归一到 0..<1440。
    static func isNight(minute: Int, start: Int) -> Bool {
        let m = ((minute % 1440) + 1440) % 1440
        let s = ((start % 1440) + 1440) % 1440
        let end = nightEndMinute
        if s >= end { return m >= s || m < end }
        return m >= s && m < end
    }

    /// 一天中的分钟数（0..<1440）。
    static func minuteOfDay(_ date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// 夜晚提示条件：在夜晚时段、在充电、正在放歌、今晚还没弹过、不在睡眠中。
    static func shouldAsk(minute: Int, start: Int, charging: Bool, playing: Bool,
                          askedNight: String, tonight: String, sleeping: Bool) -> Bool {
        isNight(minute: minute, start: start) && charging && playing && !sleeping && askedNight != tonight
    }

    /// 屏幕常亮规则：App 在前台就不息屏；进后台交还系统。
    /// 唯一例外是睡眠定时到点（releaseNow），那里直接交还，不走这条。
    static func keepScreenAwake(foreground: Bool) -> Bool { foreground }
}

// MARK: - 核心结束

/// 睡眠模式：床头看鱼池入睡。不息屏、省电、暗暖光、定时淡出。
@MainActor
@Observable
final class SleepMode {
    // 设置键（PondPicker 的「睡眠模式」一节用 @AppStorage 写同样的键）
    static let timerKey = "sleepDefaultTimer"
    static let brightnessKey = "sleepBrightness"
    static let clockKey = "sleepShowClock"
    /// 夜晚模式开始时间（分钟数，默认 23:00）：月亮按钮和夜晚提示都读它。
    static let startMinuteKey = "sleepStartMinute"
    static let askedNightKey = "sleepAskedNight"
    static let defaultBrightness = 0.15
    static let brightnessRange = 0.04...0.6

    private(set) var active = false
    private(set) var choice: SleepTimerChoice = .m45
    /// 本次睡眠的亮度（面板里调，不改默认值）。
    var brightness = SleepMode.defaultBrightness { didSet { syncPond() } }
    private(set) var phase: SleepClock.Phase = .running
    /// 画面亮度系数（到点后 30 秒从 1 落到 0）。
    private(set) var light: Double = 1 { didSet { syncPond() } }
    /// 半折叠：下半屏（鱼池那块）全黑、整块不渲染。界面按姿态设。
    var lowerBlack = false { didSet { if lowerBlack != oldValue { syncPond() } } }
    /// 剩余分钟（向上取整）；不定时 = nil。只在分钟变化时更新，免得界面每秒重算。
    private(set) var remainingMinutes: Int?
    var panelShown = false
    /// 夜晚轻提示
    var askShown = false

    @ObservationIgnored private var clock: SleepClock?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var askTimer: Timer?
    @ObservationIgnored private var panelHide: DispatchWorkItem?
    @ObservationIgnored private weak var player: SongPlayer?
    @ObservationIgnored private var controller: PondController?

    init() {
        UserDefaults.standard.register(defaults: [
            Self.timerKey: SleepTimerChoice.m45.rawValue,
            Self.brightnessKey: Self.defaultBrightness,
            Self.clockKey: true,
            Self.startMinuteKey: SleepClock.defaultStartMinute,
        ])
    }

    /// 进睡眠时从设置里读一次。
    private(set) var showClock = true

    func attach(player: SongPlayer, controller: PondController) {
        self.player = player
        self.controller = controller
        UIDevice.current.isBatteryMonitoringEnabled = true
        askTimer?.invalidate()
        askTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.checkNightAsk() }
        }
    }

    // MARK: 进 / 出

    func enter() {
        guard !active else { return }
        let d = UserDefaults.standard
        choice = SleepTimerChoice(rawValue: d.integer(forKey: Self.timerKey)) ?? .m45
        brightness = min(max(d.double(forKey: Self.brightnessKey), Self.brightnessRange.lowerBound), Self.brightnessRange.upperBound)
        showClock = d.bool(forKey: Self.clockKey)
        active = true
        askShown = false
        panelShown = false
        light = 1
        UIApplication.shared.isIdleTimerDisabled = true
        PondSFX.shared.softness = 1
        controller?.energy = 0
        controller?.sleepTarget = 1
        syncPond()
        restartClock()
    }

    func exit() {
        guard active else { return }
        timer?.invalidate(); timer = nil
        clock = nil
        active = false
        panelShown = false
        phase = .running
        light = 1
        remainingMinutes = nil
        player?.fadeGain = 1
        // 手动退出：App 还在前台就保持不息屏（前台默认常亮）
        UIApplication.shared.isIdleTimerDisabled = SleepClock.keepScreenAwake(
            foreground: UIApplication.shared.applicationState == .active)
        PondSFX.shared.softness = 0
        controller?.sleepTarget = 0
        controller?.blackout = false
    }

    /// 亮度 / 到点渐暗 / 半折叠下半屏 → 鱼池。
    private func syncPond() {
        guard active, let controller else { return }
        controller.sleepDim = Float(brightness * light)
        let black = lowerBlack || light <= 0.001
        if controller.blackout != black { controller.blackout = black }
    }

    /// 面板里换定时：从现在重新算；已经淡了一半的音量回到原来。
    func setChoice(_ c: SleepTimerChoice) {
        choice = c
        if phase == .done || phase == .dimming { UIApplication.shared.isIdleTimerDisabled = true }
        light = 1
        restartClock()
        touchPanel()
    }

    private func restartClock() {
        clock = SleepClock(choice: choice, now: CACurrentMediaTime())
        phase = .running
        player?.fadeGain = 1
        timer?.invalidate()
        // 4 拍/秒：淡出时音量一步最多变 ~0.3%，听不出台阶
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.tick() }
        }
        tick()
    }

    private func tick() {
        guard var c = clock else { return }
        let left = player.flatMap { $0.isPlaying ? $0.songRemaining : nil }
        let out = c.tick(now: CACurrentMediaTime(), songLeft: left)
        clock = c
        if let p = player, p.fadeGain != out.gain, p.isPlaying || out.gain == 1 { p.fadeGain = out.gain }
        if out.pauseNow {
            player?.pause()
            player?.fadeGain = 1      // 停了以后恢复音量：明早手动点播放不会是哑的
        }
        if out.releaseNow {
            UIApplication.shared.isIdleTimerDisabled = false   // 交还系统息屏
            timer?.invalidate(); timer = nil
        }
        if phase != out.phase { phase = out.phase }
        if abs(light - out.light) > 0.001 || (out.light == 0 && light != 0) { light = out.light }
        let mins = out.remaining.map { Int(($0 / 60).rounded(.up)) }
        if remainingMinutes != mins { remainingMinutes = mins }
    }

    // MARK: 面板

    func showPanel() {
        panelShown = true
        touchPanel()
    }

    /// 面板有操作就续 8 秒，不操作自己收起。
    func touchPanel() {
        panelHide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.panelShown = false }
        panelHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    var statusText: String {
        switch phase {
        case .done: return "已到点 · 晚安"
        case .dimming: return "音乐已停 · 渐暗中"
        case .fading: return "音乐渐弱中 · 还剩 \(remainingMinutes ?? 0) 分钟"
        case .running:
            if choice == .none { return "不定时" }
            if choice == .endOfSong { return "放完这首就停" + (remainingMinutes.map { " · 约 \($0) 分钟" } ?? "") }
            return "还剩 \(remainingMinutes ?? choice.rawValue) 分钟"
        }
    }

    // MARK: 夜晚提示

    func checkNightAsk(force: Bool = false) {
        let d = UserDefaults.standard
        let now = Date()
        let tonight = SleepClock.nightKey(now)
        let st = UIDevice.current.batteryState
        let ok = force || SleepClock.shouldAsk(
            minute: SleepClock.minuteOfDay(now),
            start: d.integer(forKey: Self.startMinuteKey),
            charging: st == .charging || st == .full,
            playing: player?.isPlaying ?? false,
            askedNight: d.string(forKey: Self.askedNightKey) ?? "",
            tonight: tonight, sleeping: active)
        guard ok, !askShown else { return }
        d.set(tonight, forKey: Self.askedNightKey)   // 弹过就算，今晚不再弹
        askShown = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.askShown = false }
    }
}
