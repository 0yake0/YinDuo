// 睡眠定时 / 淡出状态机单测。由 scripts/test-sleep-mode.sh 把 App/SleepMode.swift 里的纯逻辑段摘出来一起编译。
import Foundation

var checks = 0
func check(_ ok: Bool, _ msg: String) { checks += 1; if !ok { print("✗ \(msg)"); exit(1) } }
func near(_ a: Double, _ b: Double, _ e: Double = 0.01) -> Bool { abs(a - b) <= e }

// 1. 默认 45 分钟：前 42 分钟满音量，最后 3 分钟平方曲线淡到 0，到点发一次暂停
do {
    var c = SleepClock(choice: .m45, now: 0)
    var o = c.tick(now: 0, songLeft: 200)
    check(o.gain == 1 && o.phase == .running && near(o.remaining ?? 0, 2700), "开始满音量、剩 45 分钟")
    o = c.tick(now: 42 * 60 - 1, songLeft: 200)
    check(o.gain == 1 && o.phase == .running, "42 分钟前不淡")
    o = c.tick(now: 42 * 60 + 90, songLeft: 200)
    check(o.phase == .fading && near(Double(o.gain), 0.25), "淡出一半时音量 0.25（平方曲线），实际 \(o.gain)")
    // 淡出单调递减、每 0.25 秒一步不超过 0.006（听不出台阶）
    var prev: Float = 1, maxStep: Float = 0, pauses = 0
    var t = 42.0 * 60
    while t < 45 * 60 {
        let x = c.tick(now: t, songLeft: 200)
        check(x.gain <= prev + 1e-6, "淡出不能回升 t=\(t)")
        maxStep = max(maxStep, prev - x.gain); prev = x.gain
        if x.pauseNow { pauses += 1 }
        t += 0.25
    }
    check(maxStep < 0.006, "每拍音量变化应 < 0.006，实际 \(maxStep)")
    o = c.tick(now: 45 * 60, songLeft: 200)
    check(o.pauseNow && o.gain == 0 && o.phase == .dimming, "到点：音量 0 + 暂停")
    pauses += 1
    o = c.tick(now: 45 * 60 + 0.25, songLeft: nil)
    check(!o.pauseNow, "暂停只发一次")
    check(pauses == 1, "整个过程只暂停一次，实际 \(pauses)")
    print("45 分钟：淡出最大步长 \(String(format: "%.4f", maxStep))")
}

// 2. 到点后 30 秒画面 smoothstep 暗到 0，然后交还系统息屏（只发一次）
do {
    var c = SleepClock(choice: .m15, now: 0)
    _ = c.tick(now: 15 * 60, songLeft: 100)
    var lights: [Double] = []
    var releases = 0
    var t = 15.0 * 60
    while t <= 15 * 60 + 40 {
        let o = c.tick(now: t, songLeft: nil)
        lights.append(o.light)
        if o.releaseNow { releases += 1; check(near(t, 15 * 60 + 30, 0.3), "30 秒后交还息屏，实际 \(t - 900)") }
        t += 0.25
    }
    check(releases == 1, "交还息屏只发一次，实际 \(releases)")
    check(zip(lights, lights.dropFirst()).allSatisfy { $1 <= $0 + 1e-9 }, "渐暗单调")
    let firstStep = lights[0] - lights[1]
    check(firstStep < 0.001, "smoothstep：刚开始暗得很慢（\(firstStep)），不会一下黑")
    check(lights.last == 0, "最后全黑")
    check(c.phase == .done, "状态 done")
}

// 3. 定时比 3 分钟短：整段淡（这里用 15 分钟，淡出仍是最后 3 分钟）
do {
    let c = SleepClock(choice: .m15, now: 0)
    check(c.fadeLength == 180, "15 分钟定时淡出 3 分钟")
}

// 4. 不定时：永远满音量、不暂停、不交还息屏
do {
    var c = SleepClock(choice: .none, now: 0)
    var bad = false
    for i in 0..<20000 { let o = c.tick(now: Double(i) * 1.5, songLeft: 120); if o.gain != 1 || o.pauseNow || o.releaseNow || o.remaining != nil { bad = true } }
    check(!bad, "不定时不淡不停")
}

// 5. 放完这首：跟着歌的剩余时间走，最后 12 秒淡，剩 0.4 秒停（赶在自动切歌前）
do {
    var c = SleepClock(choice: .endOfSong, now: 0)
    var o = c.tick(now: 0, songLeft: 100)
    check(o.gain == 1 && near(o.remaining ?? 0, 99.6), "剩 100 秒 → 99.6 秒后停")
    o = c.tick(now: 93.6, songLeft: 6.4)
    check(o.phase == .fading && near(Double(o.gain), 0.25), "最后 12 秒淡，一半时 0.25，实际 \(o.gain)")
    o = c.tick(now: 99.7, songLeft: 0.3)
    check(o.pauseNow, "剩 0.4 秒内暂停")
}

// 6. 放完这首：用户中途拖进度条 → 定时跟着变；中途暂停 → 倒计时冻住
do {
    var c = SleepClock(choice: .endOfSong, now: 0)
    _ = c.tick(now: 0, songLeft: 200)
    var o = c.tick(now: 10, songLeft: 60)          // 拖到后面
    check(near(o.remaining ?? 0, 59.6), "拖进度后按新剩余算")
    o = c.tick(now: 500, songLeft: nil)            // 暂停了很久
    check(!o.pauseNow && near(o.remaining ?? 0, 59.6), "暂停时倒计时冻住，实际 \(o.remaining ?? -1)")
    o = c.tick(now: 501, songLeft: 59)
    check(o.gain == 1 && !o.pauseNow, "继续播放接着算")
}

// 7. 放完这首：tick 慢了一拍，歌已经自动切到下一首（剩余猛地变长）→ 立即到点
do {
    var c = SleepClock(choice: .endOfSong, now: 0)
    _ = c.tick(now: 0, songLeft: 3)
    let o = c.tick(now: 2.9, songLeft: 230)
    check(o.pauseNow, "已切到下一首也要停")
}

// 8. 夜晚提示：条件 + 一晚一次 + 凌晨算前一晚（开始时间默认 23:00）
do {
    let ok = SleepClock.shouldAsk(minute: 1380, start: 23 * 60, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false)
    check(ok, "23:00 充电放歌 → 弹")
    check(SleepClock.shouldAsk(minute: 60, start: 23 * 60, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false), "凌晨 1 点也弹")
    check(!SleepClock.shouldAsk(minute: 1320, start: 23 * 60, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false), "22 点不弹")
    check(!SleepClock.shouldAsk(minute: 1380, start: 23 * 60, charging: false, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false), "没充电不弹")
    check(!SleepClock.shouldAsk(minute: 1380, start: 23 * 60, charging: true, playing: false, askedNight: "", tonight: "2026-12-05", sleeping: false), "没放歌不弹")
    check(!SleepClock.shouldAsk(minute: 22 * 60, start: 22 * 60 + 30, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false), "开始时间改 22:30，22:00 不弹")
    check(SleepClock.shouldAsk(minute: 22 * 60 + 30, start: 22 * 60 + 30, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: false), "开始时间改 22:30，22:30 弹")
    check(!SleepClock.shouldAsk(minute: 1380, start: 23 * 60, charging: true, playing: true, askedNight: "2026-12-05", tonight: "2026-12-05", sleeping: false), "今晚弹过不再弹")
    check(!SleepClock.shouldAsk(minute: 1380, start: 23 * 60, charging: true, playing: true, askedNight: "", tonight: "2026-12-05", sleeping: true), "已在睡眠不弹")
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 23, minute: 30))!
    let small = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 2, minute: 0))!
    let next = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23, minute: 5))!
    check(SleepClock.nightKey(late, calendar: cal) == SleepClock.nightKey(small, calendar: cal), "23:30 和次日 2:00 是同一晚")
    check(SleepClock.nightKey(late, calendar: cal) != SleepClock.nightKey(next, calendar: cal), "第二天晚上重新算")
}

// 9. 选项齐全、默认 45
do {
    check(SleepTimerChoice.allCases.map(\.rawValue) == [15, 30, 45, 60, 90, -1, 0], "定时选项 15/30/45/60/90/放完这首/不定时")
    check(SleepTimerChoice(rawValue: 45)?.name == "45 分钟", "默认 45 分钟")
}

print("✓ 睡眠定时状态机 \(checks) 项通过")
