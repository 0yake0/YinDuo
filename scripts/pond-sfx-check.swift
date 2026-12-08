// 水声单测 + 离线导出。由 scripts/test-pond-sfx.sh 和 App/PondSFXCore.swift、App/PondSFXRig.swift 一起编译成 main 运行。
// 导出用的就是真机那套节点图（PondSFXRig 的离线渲染模式），播的是 App/Resources/Sounds 里的真实录音。
import AVFoundation
import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/pond-sfx"
let soundsDir = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "App/Resources/Sounds")
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
var checks = 0
func check(_ ok: Bool, _ msg: String) { checks += 1; if !ok { print("✗ \(msg)"); exit(1) } }

// 1. 限流：15 个字 0.3 秒内连续入水 → 实际发声数受限，且任意时刻 ≤ 3 声部
var lim = PondSFXLimiter()
var voices: [PondSFXLimiter.Voice] = []
let step = 0.3 / 15
var t = 0.0
for i in 0..<15 {
    if let v = lim.submit(x: Float(i) / 14, size: 34, now: t) { voices.append(v) }
    var tick = t
    while tick < t + step { tick += 0.005; if let v = lim.flush(now: tick) { voices.append(v) } }
    t += step
}
t += 0.1; if let v = lim.flush(now: t) { voices.append(v) }
print("15 个字 / 0.3s → 发声 \(voices.count) 个，丢弃字数 \(lim.dropped)，峰值同时声部 \(lim.peakConcurrent)")
check(voices.count <= 8 && voices.count < 15, "15 个字应被合并/限流，实际发声 \(voices.count)")
check(lim.peakConcurrent <= 3, "同时声部不得超过 3，实际 \(lim.peakConcurrent)")
check(voices.contains { $0.merged >= 2 && $0.layers == 2 }, "40ms 内的字应合成一个更厚的声")
check(voices.map(\.merged).reduce(0, +) + lim.dropped == 15, "每个字要么被合并进声部、要么被丢弃")

// 2. 窗口：间隔 > 40ms 的两个字不合并；单字不加厚
var l2 = PondSFXLimiter()
check(l2.submit(x: 0.5, size: 30, now: 0) == nil, "首字先攒窗口")
let first = l2.submit(x: 0.5, size: 30, now: 0.2)
check(first?.merged == 1 && first?.layers == 1, "隔得远的单个字原样发出")

// 3. 声部已满时新的被丢弃
var l3 = PondSFXLimiter(); l3.voiceLife = 1
var got = 0
for i in 0..<6 { _ = l3.submit(x: 0.5, size: 30, now: Double(i) * 0.05); if l3.flush(now: Double(i) * 0.05 + 0.05) != nil { got += 1 } }
check(got == 3 && l3.dropped >= 2, "声部满 3 后应丢弃，got=\(got) dropped=\(l3.dropped)")

// 4. 声像 / 音量 / 睡眠柔化
check(PondSFXMix.panValue(0) < -0.7 && PondSFXMix.panValue(1) > 0.7 && abs(PondSFXMix.panValue(0.5)) < 1e-4, "声像应随 x 左右移动且不贴死一边")
check(PondSFXMix.masterGain(volume: 0) == 0, "音量 0 = 静音")
check(PondSFXMix.masterGain(volume: 0.5) < 0.4, "默认音量偏低")
let g1 = PondSFXMix.masterGain(volume: 1, softness: 1), g0 = PondSFXMix.masterGain(volume: 1, softness: 0)
check(abs(g1 - g0 * 0.5) < 1e-4, "睡眠模式音量减半")
check(PondSFXMix.softnessCutoff(1) < PondSFXMix.softnessCutoff(0), "睡眠柔化更闷")

// 5. 选样：字越大越低；不连着重复同一个版本；索引都在范围内
let defSel = PondSFXSelection()
let defSplash = defSel.splashNames
check(PondSFXBank.splashBase(size: 20) < PondSFXBank.splashBase(size: 36) && PondSFXBank.splashBase(size: 36) < PondSFXBank.splashBase(size: 60), "字越大用越低的版本")
var rngS = PondSFXRandom(seed: 5), lastS: Int? = nil, repeats = 0
for _ in 0..<200 {
    let i = PondSFXBank.splashIndex(size: 34, roll: rngS.unit(), last: lastS)
    check(i >= 0 && i < PondSFXBank.tierCount, "选样越界")
    if i == lastS { repeats += 1 }
    lastS = i
}
check(repeats == 0, "同一字号连着落水不应重复同一个版本，重复 \(repeats) 次")

// 6. 划水包络：随速度、抬手 0.4s 淡出
var env = PondSwishEnvelope()
var now = 0.0
for _ in 0..<60 { env.drag(speed: 1.0, now: now); env.tick(now: now, dt: 1.0 / 60); now += 1.0 / 60 }
let steady = env.level
check(steady > 0.4, "划动中应有音量 \(steady)")
var slow = PondSwishEnvelope(); var tt = 0.0
for _ in 0..<60 { slow.drag(speed: 0.2, now: tt); slow.tick(now: tt, dt: 1.0 / 60); tt += 1.0 / 60 }
check(slow.level < steady * 0.6, "划得慢应更轻")
var lv: [Float] = []
for _ in 0..<60 { now += 1.0 / 60; lv.append(env.tick(now: now, dt: 1.0 / 60)) }
check(lv.last == 0 && !env.isActive, "抬手后应完全淡出")
let fadeEnd = Double(lv.firstIndex(of: 0)! + 1) / 60   // 抬手后（含 0.12s 保持）到静音
check(fadeEnd >= 0.4 && fadeEnd <= 0.12 + 0.4 + 0.05, "抬手 0.4s 淡出（含 0.12s 保持），实际 \(fadeEnd)s")

// 6b. 单一循环：第一个 drag 事件就有不为零的音量（不从 0 爬）；很慢也有底；很快不超 0.9；一次性事件（点一下）同样出声、之后淡出
var e1 = PondSwishEnvelope()
e1.drag(speed: 0.0, now: 0)
check(e1.level >= PondSwishEnvelope.startLevel && PondSwishEnvelope.startLevel > 0.05, "一碰就应有起始音量，实际 \(e1.level)")
check(PondSwishEnvelope.gain(forSpeed: 0) == PondSwishEnvelope.startLevel, "速度 0 时音量 = 起始音量")
check(PondSwishEnvelope.gain(forSpeed: 0.3) < PondSwishEnvelope.gain(forSpeed: 1.0) && PondSwishEnvelope.gain(forSpeed: 9) <= 0.9 + 1e-4, "音量随速度单调、封顶 0.9")
var e2 = PondSwishEnvelope(); var t2 = 0.0
e2.drag(speed: 0.4, now: t2); e2.tick(now: t2, dt: 1.0 / 60)
check(e2.isActive && !e2.isIdle(now: t2), "只来一个 drag 事件（点一下）也应起声，实际 level \(e2.level)")
var e2lv: Float = 0
for _ in 0..<90 { t2 += 1.0 / 60; e2lv = e2.tick(now: t2, dt: 1.0 / 60) }
check(e2lv == 0 && e2.isIdle(now: t2), "点一下之后也应淡出")
var e3 = PondSwishEnvelope(); var t3 = 0.0
for k in 0..<30 { e3.drag(speed: 0.2 + Float(k) * 0.05, now: t3); let before = e3.level; e3.tick(now: t3, dt: 1.0 / 60); check(abs(e3.level - before) < 0.1, "音量变化应平滑"); t3 += 1.0 / 60 }

// 7. 素材：全部存在、44.1k 单声道、时长合理、峰值不削波
func loadBuf(_ name: String) -> AVAudioPCMBuffer? {
    guard let f = try? AVAudioFile(forReading: soundsDir.appendingPathComponent(name + ".caf")),
          let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return nil }
    return b
}
let allNames = PondSFXCatalog.allNames
print("目录素材 \(allNames.count) 个")
let onDisk = Set((try! FileManager.default.contentsOfDirectory(atPath: soundsDir.path)).filter { $0.hasSuffix(".caf") }.map { String($0.dropLast(4)) })
check(onDisk == Set(allNames), "Resources/Sounds 应该刚好是目录里的素材：多出 \(onDisk.subtracting(allNames).sorted())，缺 \(Set(allNames).subtracting(onDisk).sorted())")
for n in allNames {
    guard let b = loadBuf(n) else { check(false, "素材缺失或无法解码：\(n).caf"); continue }
    let secs = Double(b.frameLength) / b.format.sampleRate
    let pk = (0..<Int(b.frameLength)).map { abs(b.floatChannelData![0][$0]) }.max() ?? 0
    check(b.format.sampleRate == 44100 && b.format.channelCount == 1, "\(n) 应为 44.1k 单声道")
    let ok: Bool
    if n.hasPrefix("pond_swish_") { ok = secs >= 2 && secs <= 3.5 }
    else if n.hasPrefix("pond_amb_") { ok = secs >= 19 && secs <= 21 }
    else { ok = secs > 0.1 && secs < 1.0 }
    check(ok, "\(n) 时长异常 \(secs)s")
    check(pk > 0.25 && pk < 1.0, "\(n) 峰值异常 \(pk)")
}
// 循环首尾无缝：首尾样本差不大
for n in allNames where n.hasPrefix("pond_swish_") || n.hasPrefix("pond_amb_") {
    let lb = loadBuf(n)!
    let d = lb.floatChannelData![0]
    let seam = abs(d[Int(lb.frameLength) - 1] - d[0])
    check(seam < 0.15, "\(n) 循环首尾应接得上，跳变 \(seam)")
}
// 默认选择不变：入水 A5、点水 B3、划水 E6、鱼吃字 = 跟随入水
check(defSel.impact == "a5" && defSel.touch == "b3" && defSel.swish == "e6" && defSel.eat == "follow" && defSel.ambience == "off", "默认选择应保持 入水A5 / 点水B3 / 划水E6 / 吃字跟随入水 / 底声关")
check(defSel.splashNames.first == "pond_splash_a5_hi" && defSel.touchNames.first == "pond_touch_b3_a" && defSel.eatNames.first == "pond_eat_a5_a" && defSel.swishName == "pond_swish_e6" && defSel.ambienceName == nil, "默认选择对应的素材名不对")

// 7b. 目录：每个槽位的选项数、中文名不含 ID、存值不认识回默认、每个选项都能解析出可加载的 buffer
let counts = Dictionary(uniqueKeysWithValues: PondSFXSlot.allCases.map { ($0, $0.options.count) })
print("选项数：入水 \(counts[.impact]!) 点水 \(counts[.touch]!) 划水 \(counts[.swish]!) 鱼吃字 \(counts[.eat]!) 底声 \(counts[.ambience]!)")
check(counts[.impact] == 7 && counts[.touch] == 7 && counts[.swish] == 9 && counts[.eat] == 8 && counts[.ambience] == 3, "选项数不对 \(counts)")
for slot in PondSFXSlot.allCases {
    check(Set(slot.options.map(\.id)).count == slot.options.count, "\(slot) 选项 id 重复")
    check(slot.options.contains { $0.id == slot.defaultID }, "\(slot) 默认值不在选项里")
    check(slot.resolve("不存在") == slot.defaultID && slot.resolve(nil) == slot.defaultID, "\(slot) 存值不认识应回默认")
    for o in slot.options {
        let hasLatinID = o.name.range(of: "\\b[A-Ea-e][0-9]\\b|[0-9]{4,}", options: .regularExpression) != nil
        check(!o.name.isEmpty && !hasLatinID, "\(slot) 选项标签不应显示 ID：\(o.name)")
    }
}
let probe = PondSFXRig(soundsDir: soundsDir, offline: true)
var loaded = 0
for slot in PondSFXSlot.allCases {
    for o in slot.options {
        var sel = PondSFXSelection()
        switch slot {
        case .impact: sel.impact = o.id
        case .touch: sel.touch = o.id
        case .swish: sel.swish = o.id
        case .eat: sel.eat = o.id
        case .ambience: sel.ambience = o.id
        }
        let names: [String]
        switch slot {
        case .impact: names = sel.splashNames
        case .touch: names = sel.touchNames
        case .swish: names = [sel.swishName]
        case .eat: names = sel.eatNames
        case .ambience: names = sel.ambienceName.map { [$0] } ?? []
        }
        check(slot == .ambience && o.id == "off" ? names.isEmpty : !names.isEmpty, "\(slot)/\(o.id) 应解析出素材")
        for n in names {
            check(probe.buffer(n) != nil, "\(slot)/\(o.id) 的素材 \(n) 加载不出 buffer")
            loaded += 1
        }
    }
}
// 鱼吃字「跟随入水」：入水每个选项都有对应的吃字短版
for imp in PondSFXSlot.impact.options.map(\.id) {
    var sel = PondSFXSelection(); sel.impact = imp
    for n in sel.eatNames { check(probe.buffer(n) != nil, "跟随入水 \(imp) 的吃字素材 \(n) 加载不出") }
    check(sel.eatNames != PondSFXSelection().eatNames || imp == "a5", "跟随入水应随入水所选声音变化")
}
check(probe.loadFailures.isEmpty, "加载失败 \(probe.loadFailures)")
print("全部槽位 × 全部选项：\(loaded) 个素材引用都能加载出 buffer")

// 7c. 切换后生效（UserDefaults 持久化 + 解析出新素材）
let suite = UserDefaults(suiteName: "pond-sfx-test")!
suite.removePersistentDomain(forName: "pond-sfx-test")
check(PondSFXSelection(defaults: suite) == PondSFXSelection(), "空设置应是默认选择")
suite.set("a3", forKey: PondSFXSlot.impact.storageKey)
suite.set("b5", forKey: PondSFXSlot.touch.storageKey)
suite.set("e8", forKey: PondSFXSlot.swish.storageKey)
suite.set("b2", forKey: PondSFXSlot.eat.storageKey)
suite.set("d", forKey: PondSFXSlot.ambience.storageKey)
let chosen = PondSFXSelection(defaults: suite)
check(chosen.splashNames.first == "pond_splash_a3_hi" && chosen.touchNames.first == "pond_touch_b5_a" && chosen.swishName == "pond_swish_e8"
      && chosen.eatNames == ["pond_touch_b2_b", "pond_touch_b2_a"] && chosen.ambienceName == "pond_amb_d", "切换后应解析出新选择的素材 \(chosen)")
suite.set("垃圾值", forKey: PondSFXSlot.swish.storageKey)
check(PondSFXSelection(defaults: suite).swish == "e6", "存了不认识的值应回默认")
suite.removePersistentDomain(forName: "pond-sfx-test")

// 8. 离线渲染：同一套节点图
func stats(_ a: [Float]) -> (peak: Float, rms: Float) {
    (a.map { abs($0) }.max() ?? 0, sqrt(a.reduce(0) { $0 + $1 * $1 } / Float(max(a.count, 1))))
}
func rms(_ a: [Float], _ from: Double, _ to: Double) -> Float { stats(Array(a[Int(from * 44100)..<min(a.count, Int(to * 44100))])).rms }
func write(_ name: String, _ l: [Float], _ r: [Float]) {
    let path = "\(outDir)/\(name).wav"
    try! PondSFXWav.stereo(l, r).write(to: URL(fileURLWithPath: path))
    print("wav \(path)  \(String(format: "%.2f", Double(l.count) / 44100))s peak \(String(format: "%.2f", max(stats(l).peak, stats(r).peak)))")
}

/// 跑一段离线场景。`events(t, rig)` 每个 512 帧块调一次。
func scene(seconds: Double, volume: Float = 0.5, softness: Float = 0, ambVolume: Float = 0.5, setup: ((PondSFXRig) -> Void)? = nil, _ events: (Double, PondSFXRig) -> Void) -> ([Float], [Float]) {
    let rig = PondSFXRig(soundsDir: soundsDir, offline: true)
    var sim = 0.0
    rig.clock = { sim }
    rig.configure(masterGain: PondSFXMix.masterGain(volume: volume, softness: softness), softness: softness,
                  ambienceGain: PondSFXMix.masterGain(volume: ambVolume, softness: softness))
    setup?(rig)
    var l = [Float](), r = [Float]()
    let block = 512
    while sim < seconds {
        events(sim, rig)
        rig.tick()
        let (bl, br) = rig.renderOffline(frames: block)
        l += bl; r += br
        sim += Double(block) / 44100
    }
    check(rig.loadFailures.isEmpty, "素材加载失败 \(rig.loadFailures)")
    rig.stop()
    return (l, r)
}

// 8.1 单个入水（小/中/大字，居中）
for (name, size) in [("1-入水-小字", 22), ("2-入水-中字", 36), ("3-入水-大字", 60)] as [(String, Float)] {
    var fired = false
    let (l, r) = scene(seconds: 0.8) { _, rig in if !fired { fired = true; rig.trigger(defSplash[PondSFXBank.splashBase(size: size)], x: 0.5, gain: 1) } }
    check(stats(l).peak > 0.05, "\(name) 渲染应有声音 peak=\(stats(l).peak)")
    write(name, l, r)
}

// 8.2 一句歌词 8 个字连续落水（经限流器，左到右散开），后面再来一句
var lim2 = PondSFXLimiter()
var fire: [(Double, Float, Float)] = []
for line in 0..<2 { for i in 0..<8 { fire.append((0.1 + Double(line) * 1.8 + Double(i) * 0.045, 0.15 + 0.7 * Float(i) / 7, i % 4 == 0 ? 44 : 32)) } }
var idx = 0, played = 0, lastSp: Int? = nil
var rngV = PondSFXRandom(seed: 9)
func fireVoice(_ v: PondSFXLimiter.Voice, _ rig: PondSFXRig) {
    played += 1
    let i = PondSFXBank.splashIndex(size: v.size, roll: rngV.unit(), last: lastSp); lastSp = i
    rig.trigger(defSplash[v.layers == 2 ? min(i + 1, 3) : i], x: v.x, gain: v.gainBoost)
}
let (ll, lr) = scene(seconds: 3.4) { now, rig in
    while idx < fire.count && fire[idx].0 <= now {
        if let v = lim2.submit(x: fire[idx].1, size: fire[idx].2, now: now) { fireVoice(v, rig) }
        idx += 1
    }
    if let v = lim2.flush(now: now) { fireVoice(v, rig) }
}
print("两句歌词 16 个字 → 实际发声 \(played) 个（峰值同时 \(lim2.peakConcurrent)，丢弃 \(lim2.dropped) 字）")
check(played > 0 && played <= 16 && lim2.peakConcurrent <= 3, "歌词落水应经限流")
check(stats(ll).peak < 1.0, "一句歌词连续落水不削波 peak=\(stats(ll).peak)")
write("4-入水-一句歌词8字连续落水", ll, lr)

// 8.3 点水 3 下
var tf = [false, false, false]
let (dl, dr) = scene(seconds: 1.6) { now, rig in
    if now >= 0.0 && !tf[0] { tf[0] = true; rig.trigger("pond_touch_b3_a", x: 0.2, gain: 0.7) }
    if now >= 0.5 && !tf[1] { tf[1] = true; rig.trigger("pond_touch_b3_b", x: 0.5, gain: 1) }
    if now >= 1.0 && !tf[2] { tf[2] = true; rig.trigger("pond_touch_b3_c", x: 0.85, gain: 1) }
}
write("5-点水-3下", dl, dr)
check(rms(dl, 0, 0.2) > rms(dr, 0, 0.2) && rms(dr, 1.0, 1.2) > rms(dl, 1.0, 1.2), "点水声像左右应分开")

// 8.4 划水 3 秒：手指 0~2.5 秒从左划到右（速度起伏），之后抬手（导出多留 0.7s 听淡出）
let (sl, sr) = scene(seconds: 3.2) { now, rig in
    if now < 2.5 { rig.drag(speed: 0.9 + 0.5 * Float(sin(now * 3)), x: Float(now / 2.5)) }
}
write("6-划水-3秒", sl, sr)
let during = rms(sl, 0.5, 2.4), after = rms(sl, 3.1, 3.2)
print(String(format: "划水 RMS：划动中 %.4f → 抬手后 0.6~0.7s %.5f", during, after))
check(during > 0.003, "划水应有可闻水流")
check(after < during * 0.02, "手指停后水流应淡出")
check(rms(sr, 2.0, 2.4) > rms(sl, 2.0, 2.4), "划到右边时声像偏右")

// 8.4b 点一下水面 + 马上抬手：只有一两个 drag 事件，第一个事件就要出声（零延迟），再淡出
let (fl, fr) = scene(seconds: 1.6) { now, rig in
    if now >= 0.1 && now < 0.12 { rig.drag(speed: 0.3, x: 0.5) }
}
check(rms(fl, 0.1, 0.25) > 0.0015, "单个 drag 事件也应立刻有声 rms=\(rms(fl, 0.1, 0.25))")
check(rms(fl, 1.3, 1.6) < rms(fl, 0.1, 0.25) * 0.02, "单个 drag 之后应淡出")

// 8.5 鱼吃字
var ef = false
let (el, er) = scene(seconds: 0.5) { _, rig in if !ef { ef = true; rig.trigger("pond_eat_a5_a", x: 0.5, gain: 0.5) } }
write("7-鱼吃字", el, er)

// 8.6 睡眠柔化：同一声入水，softness=1 更轻更闷
func oneSplash(softness: Float) -> [Float] {
    var f = false
    return scene(seconds: 0.6, softness: softness) { _, rig in if !f { f = true; rig.trigger("pond_splash_a5_mid", x: 0.5, gain: 1) } }.0
}
let normal = oneSplash(softness: 0), soft = oneSplash(softness: 1)
write("8-入水-睡眠柔化(softness=1)", soft, soft)
check(stats(soft).rms < stats(normal).rms * 0.55, "softness=1 应更轻（音量减半 + 低通）normal=\(stats(normal).rms) soft=\(stats(soft).rms)")
/// 高频占比：二阶差分能量 / 总能量（二阶差分对高频的增益 ∝ f²，对低频几乎不放大）
func hf(_ a: [Float]) -> Float {
    var hi: Float = 0
    for i in 2..<a.count { let d = a[i] - 2 * a[i - 1] + a[i - 2]; hi += d * d }
    return hi / max(a.reduce(0) { $0 + $1 * $1 }, 1e-9)
}
check(hf(soft) < hf(normal) * 0.3, "softness=1 应更闷 hf normal=\(hf(normal)) soft=\(hf(soft))")

// 8.7 音量 0 静音
var zf = false
let mute = scene(seconds: 0.5, volume: 0) { _, rig in if !zf { zf = true; rig.trigger("pond_splash_a5_mid", x: 0.5, gain: 1) } }.0
check(stats(mute).peak < 1e-5, "音量 0 应静音 peak=\(stats(mute).peak)")

// 9. 每个槽位每个选项离线渲染：真能出声（非静音、不削波）
var audible = 0
for slot in PondSFXSlot.allCases where slot != .ambience {
    for o in slot.options {
        var sel = PondSFXSelection()
        switch slot {
        case .impact: sel.impact = o.id
        case .touch: sel.touch = o.id
        case .swish: sel.swish = o.id
        case .eat: sel.eat = o.id
        case .ambience: break
        }
        var fired = false
        let (l, _) = scene(seconds: slot == .swish ? 1.2 : 1.0, setup: { $0.setSwish(sel.swishName) }) { now, rig in
            switch slot {
            case .impact: if !fired { fired = true; rig.trigger(sel.splashNames[1], x: 0.5, gain: 1) }
            case .touch: if !fired { fired = true; rig.trigger(sel.touchNames[1], x: 0.5, gain: 1) }
            case .eat: if !fired { fired = true; rig.trigger(sel.eatNames[0], x: 0.5, gain: 0.5) }
            case .swish: if now < 0.8 { rig.drag(speed: 0.9, x: 0.5) }
            case .ambience: break
            }
        }
        let st = stats(l)
        check(st.peak > 0.004 && st.peak < 1.0, "\(slot)/\(o.id) 渲染应有声且不削波 peak=\(st.peak)")
        audible += 1
    }
}
print("入水/点水/划水/吃字 \(audible) 个选项离线渲染都出声")

// 9b. 切换后生效：划水在途换素材，输出随之变化（不同素材的波形不同）；换回去又变回来
func swishScene(_ names: [String]) -> [Float] {
    var step = 0
    return scene(seconds: 1.6, setup: { $0.setSwish(names[0]) }) { now, rig in
        if now < 1.5 { rig.drag(speed: 0.9, x: 0.5) }
        if now >= 0.5 && step == 0 && names.count > 1 { step = 1; rig.setSwish(names[1]) }
    }.0
}
let swA = swishScene(["pond_swish_e6"]), swB = swishScene(["pond_swish_e8"]), swAB = swishScene(["pond_swish_e6", "pond_swish_e8"])
func diff(_ x: [Float], _ y: [Float], _ from: Double, _ to: Double) -> Float {
    let a = Int(from * 44100), b = min(Int(to * 44100), x.count, y.count)
    var d: Float = 0
    for i in a..<b { d += abs(x[i] - y[i]) }
    return d / Float(b - a)
}
check(diff(swA, swB, 0.1, 0.4) > 0.001, "不同划水素材渲染出来应该不同")
check(diff(swAB, swA, 0.1, 0.45) < 1e-4, "切换前 E6 一致")
check(diff(swAB, swB, 0.8, 1.4) < diff(swAB, swA, 0.8, 1.4), "划水中途切到 E8 后输出应更接近 E8")

// 9c. 环境底声：关 → 不出声；选中 → 出声；中途改关 → 停；睡眠 softness 作用于底声（更轻更闷）；底声音量单独可调
func ambScene(_ name: String?, softness: Float = 0, vol: Float = 0.5, offAt: Double? = nil) -> [Float] {
    var off = false
    return scene(seconds: 2.0, softness: softness, ambVolume: vol, setup: { $0.setAmbience(name) }) { now, rig in
        if let t = offAt, now >= t, !off { off = true; rig.setAmbience(nil) }
    }.0
}
check(stats(ambScene(nil)).peak < 1e-5, "底声关 = 静音")
for id in ["c", "d"] {
    let nm = "pond_amb_\(id)"
    let on = ambScene(nm)
    check(stats(on).rms > 0.003, "底声 \(id) 应出声 rms=\(stats(on).rms)")
    check(stats(ambScene(nm, vol: 1)).rms > stats(on).rms * 1.5, "底声音量滑条应单独起作用")
    check(stats(ambScene(nm, vol: 0)).peak < 1e-5, "底声音量 0 = 静音")
    let soft = ambScene(nm, softness: 1)
    check(stats(soft).rms < stats(on).rms * 0.55, "睡眠 softness=1 应让底声更轻 \(stats(soft).rms) vs \(stats(on).rms)")
    check(hf(soft) < hf(on) * 0.5 || stats(soft).rms < 1e-5, "睡眠 softness=1 应让底声更闷 \(hf(soft)) vs \(hf(on))")
    let cut = ambScene(nm, offAt: 1.0)
    check(rms(cut, 0.3, 0.9) > 0.003 && rms(cut, 1.3, 2.0) < 1e-5, "底声中途改关应停 \(rms(cut, 0.3, 0.9)) → \(rms(cut, 1.3, 2.0))")
}
write("9-环境底声-小溪", ambScene("pond_amb_d"), ambScene("pond_amb_d"))

// 9d. 底声不挤占入水声：底声开着时入水声照样响（总音量独立，互不影响）
var f9 = false
let mixed = scene(seconds: 1.0, setup: { $0.setAmbience("pond_amb_c") }) { _, rig in if !f9 { f9 = true; rig.trigger(defSplash[1], x: 0.5, gain: 1) } }.0
check(stats(mixed).peak < 1.0, "底声 + 入水不削波")

print("鱼池水声：\(checks) 项通过")
