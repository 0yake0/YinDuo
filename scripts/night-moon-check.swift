// 月亮按时出现 / 夜晚时段规则单测。由 scripts/test-night-moon.sh 把 App/SleepMode.swift 的纯逻辑段摘出来一起编译。
import Foundation

var checks = 0
func check(_ ok: Bool, _ msg: String) { checks += 1; if !ok { print("✗ \(msg)"); exit(1) } }
func hm(_ h: Int, _ m: Int = 0) -> Int { h * 60 + m }

// 1. 默认 23:00 开始：[23:00, 次日 05:00)
do {
    let s = SleepClock.defaultStartMinute
    check(s == hm(23), "默认开始时间 23:00")
    check(SleepClock.nightEndMinute == hm(5), "结束时间 05:00")
    check(!SleepClock.isNight(minute: hm(22, 59), start: s), "22:59 不显示")
    check(SleepClock.isNight(minute: hm(23), start: s), "23:00 整点显示")
    check(SleepClock.isNight(minute: hm(23, 59), start: s), "23:59 显示")
    check(SleepClock.isNight(minute: 0, start: s), "00:00 跨午夜仍显示")
    check(SleepClock.isNight(minute: hm(4, 59), start: s), "04:59 显示")
    check(!SleepClock.isNight(minute: hm(5), start: s), "05:00 整点消失")
    check(!SleepClock.isNight(minute: hm(12), start: s), "中午不显示")
}

// 2. 自定义开始时间
do {
    let s = hm(21, 30)
    check(!SleepClock.isNight(minute: hm(21, 29), start: s), "21:30 开始：21:29 不显示")
    check(SleepClock.isNight(minute: hm(21, 30), start: s), "21:30 开始：21:30 显示")
    check(SleepClock.isNight(minute: hm(2), start: s), "21:30 开始：凌晨 2 点显示")
    check(!SleepClock.isNight(minute: hm(6), start: s), "21:30 开始：06:00 不显示")
    // 开始时间在 05:00 之后的白天（极端设置）：一直到次日 05:00
    let day = hm(18)
    check(SleepClock.isNight(minute: hm(18), start: day) && SleepClock.isNight(minute: hm(4), start: day), "18:00 开始到次日 05:00")
    check(!SleepClock.isNight(minute: hm(17, 59), start: day) && !SleepClock.isNight(minute: hm(5), start: day), "18:00 开始：17:59/05:00 不显示")
}

// 3. 开始时间设在午夜后（00:00–04:59）：当天开始、当天 05:00 结束，不跨天
do {
    let s = hm(1)
    check(!SleepClock.isNight(minute: hm(0, 30), start: s), "01:00 开始：00:30 不显示")
    check(SleepClock.isNight(minute: hm(1), start: s), "01:00 开始：01:00 显示")
    check(SleepClock.isNight(minute: hm(4, 59), start: s), "01:00 开始：04:59 显示")
    check(!SleepClock.isNight(minute: hm(5), start: s), "01:00 开始：05:00 不显示")
    check(!SleepClock.isNight(minute: hm(23), start: s), "01:00 开始：23:00 不显示")
    check(SleepClock.isNight(minute: 0, start: 0) && !SleepClock.isNight(minute: hm(23, 59), start: 0), "00:00 开始：23:59 不算")
    // 开始时间正好 05:00 → 一整天
    check(SleepClock.isNight(minute: hm(5), start: hm(5)) && SleepClock.isNight(minute: hm(4, 59), start: hm(5)), "05:00 开始 = 全天")
}

// 4. 越界分钟数归一
do {
    check(SleepClock.isNight(minute: hm(23) + 1440, start: hm(23)), "分钟 +1440 归一")
    check(SleepClock.isNight(minute: -60, start: hm(23)), "分钟 -60 = 23:00")
    check(SleepClock.isNight(minute: hm(23, 30), start: hm(23) - 1440), "开始时间 -1440 归一")
}

// 5. minuteOfDay
do {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 23, minute: 17, second: 40))!
    check(SleepClock.minuteOfDay(d, calendar: cal) == hm(23, 17), "23:17:40 → 1397")
    let z = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 0, minute: 0))!
    check(SleepClock.minuteOfDay(z, calendar: cal) == 0, "午夜 → 0")
}

// 6. 夜晚提示跟开始时间走（不再写死 23 点）
do {
    func ask(_ m: Int, _ s: Int) -> Bool {
        SleepClock.shouldAsk(minute: m, start: s, charging: true, playing: true, askedNight: "", tonight: "x", sleeping: false)
    }
    check(ask(hm(22), hm(22)), "开始 22:00 → 22:00 弹")
    check(!ask(hm(22), hm(23)), "开始 23:00 → 22:00 不弹")
    check(!ask(hm(5), hm(23)), "05:00 不弹")
}

// 7. 前台不息屏：前台常亮、后台交还
do {
    check(SleepClock.keepScreenAwake(foreground: true), "前台不息屏")
    check(!SleepClock.keepScreenAwake(foreground: false), "后台交还系统息屏")
}

print("✓ night-moon \(checks) 项通过")
