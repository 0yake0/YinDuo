import Darwin
import Foundation

// 鱼池水声 · 纯逻辑（只依赖 Foundation，可脱离 App 离线编译、测试）：限流合并、声像/音量曲线、划水包络、选样规则。
// 声音本身是 Freesound CC0 真实录音 + 第一版程序合成（App/Resources/Sounds/*.caf，来源见 CREDITS.txt，处理脚本 scripts/make-pond-sfx-assets.py）。
// 设置里每个槽位的全部候选见 PondSFXSlot / PondSFXCatalog。
// 播放层见 PondSFXRig.swift / PondSFX.swift。

// MARK: - 小工具

struct PondSFXRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    /// -1…1
    mutating func next() -> Float {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(Int64(bitPattern: z)) / Float(Int64.max)
    }
    /// 0…1
    mutating func unit() -> Float { abs(next()) }
}

@inline(__always) func pondClamp(_ v: Float, _ lo: Float = 0, _ hi: Float = 1) -> Float { min(hi, max(lo, v)) }

// MARK: - 限流与合并

/// 入水声的限流器（纯逻辑，时间由调用方传入，便于测试）。
/// - 40ms 窗口内连着落水的字合成一个更厚的声（取最大字号、位置取平均、layers = 2）。
/// - 任意时刻最多 3 个入水声部在响；满了新的直接丢弃（一句歌词十几个字连着掉，听起来是一阵水花，不是噼里啪啦）。
struct PondSFXLimiter {
    struct Voice: Equatable {
        var x: Float
        var size: Float
        var merged: Int
        var layers: Int { merged >= 2 ? 2 : 1 }
        var gainBoost: Float { merged >= 2 ? min(1.25, 1 + 0.08 * Float(merged - 1)) : 1 }
    }

    var window: Double = 0.04
    var maxVoices = 3
    /// 一个入水声部算占用多久（略短于样本实际长度，尾巴衰减后听不出）。
    var voiceLife: Double = 0.22

    private var pending: (start: Double, xSum: Float, size: Float, n: Int)?
    private var ends: [Double] = []
    private(set) var dropped = 0
    private(set) var emitted = 0
    private(set) var peakConcurrent = 0

    /// 窗口到点的时刻（调用方据此安排一次 flush）；没有待发的就是 nil。
    var dueAt: Double? { pending.map { $0.start + window } }

    /// 登记一次字入水。若上一个窗口已到点，会先把它发出去（返回）。
    mutating func submit(x: Float, size: Float, now: Double) -> Voice? {
        let out = flush(now: now)
        if var p = pending {
            p.xSum += x; p.size = max(p.size, size); p.n += 1
            pending = p
        } else {
            pending = (now, x, size, 1)
        }
        return out
    }

    /// 窗口到点就发出合并后的声部；声部已满则丢弃。
    mutating func flush(now: Double) -> Voice? {
        guard let p = pending, now - p.start >= window - 0.001 else { return nil }
        pending = nil
        ends.removeAll { $0 <= now }
        guard ends.count < maxVoices else { dropped += p.n; return nil }
        ends.append(now + voiceLife)
        peakConcurrent = max(peakConcurrent, ends.count)
        emitted += 1
        return Voice(x: p.xSum / Float(p.n), size: p.size, merged: p.n)
    }
}

// MARK: - 选项目录（设置里每个槽位的全部候选声音）

struct PondSFXOption: Identifiable, Equatable {
    let id: String
    let name: String
}

/// 水声的 5 个槽位。每个槽位在设置里一个选择器，选择存 UserDefaults（storageKey），切换即时生效。
/// 选项的 id 对应 App/Resources/Sounds 里的素材名（scripts/make-pond-sfx-assets.py 生成），设置里只显示中文名。
enum PondSFXSlot: String, CaseIterable, Identifiable {
    case impact, touch, swish, eat, ambience
    var id: String { rawValue }

    var storageKey: String {
        switch self {
        case .impact: "pondSFXImpactSound"
        case .touch: "pondSFXTouchSound"
        case .swish: "pondSFXSwishSound"
        case .eat: "pondSFXEatSound"
        case .ambience: "pondSFXAmbience"
        }
    }

    var title: String {
        switch self {
        case .impact: "入水（字落水）"
        case .touch: "点水（手指点）"
        case .swish: "划水（手指划）"
        case .eat: "鱼吃字"
        case .ambience: "环境底声"
        }
    }

    var defaultID: String {
        switch self {
        case .impact: "a5"      // 单滴水滴
        case .touch: "b3"       // 小水珠（二）
        case .swish: "e6"       // 水面轻动
        case .eat: "follow"     // 跟随入水（入水所选声音的高调短版）
        case .ambience: "off"
        }
    }

    var options: [PondSFXOption] {
        switch self {
        case .impact:
            return [("synth", "合成 · 叮咚扑通"), ("a1", "石子落池塘"), ("a2", "石子落池塘（二）"), ("a3", "鱼拍水"),
                    ("a4", "鱼拍水（二）"), ("a5", "单滴水滴"), ("a6", "小石子落水")].map(PondSFXOption.init)
        case .touch:
            return [("synth", "合成 · 啵"), ("b1", "脆滴"), ("b2", "小水珠"), ("b3", "小水珠（二）"),
                    ("b4", "单气泡"), ("b5", "水下冒泡"), ("b6", "撩水")].map(PondSFXOption.init)
        case .swish:
            return [("synth", "合成 · 流水"), ("e1", "水里划一下"), ("e2", "浴缸轻划"), ("e3", "短促一划"), ("e4", "轻划桨"),
                    ("e5", "水面轻晃"), ("e6", "水面轻动"), ("e7", "手搅漩涡"), ("e8", "搅水")].map(PondSFXOption.init)
        case .eat:
            return [("blip", "合成 · 轻啵"), ("follow", "跟随入水"), ("b1", "脆滴"), ("b2", "小水珠"), ("b3", "小水珠（二）"),
                    ("b4", "单气泡"), ("b5", "水下冒泡"), ("b6", "撩水")].map(PondSFXOption.init)
        case .ambience:
            return [("off", "关"), ("c", "颂钵 · 冥想"), ("d", "小溪")].map(PondSFXOption.init)
        }
    }

    /// 存的值不认识（旧版本 / 手改）就回默认。
    func resolve(_ stored: String?) -> String {
        if let s = stored, options.contains(where: { $0.id == s }) { return s }
        return defaultID
    }

    func name(of id: String) -> String { options.first { $0.id == id }?.name ?? id }
}

extension PondSFXOption {
    fileprivate init(_ t: (String, String)) { self.init(id: t.0, name: t.1) }
}

/// 选项 → 素材名（App/Resources/Sounds/<name>.caf）。
enum PondSFXCatalog {
    static let ambienceVolumeKey = "pondSFXAmbVolume"
    static let defaultAmbienceVolume = 0.5

    /// 入水：由高到低四档（字越大越低越闷）。
    static func splashNames(impact: String) -> [String] { ["hi", "mid", "lo", "xl"].map { "pond_splash_\(impact)_\($0)" } }
    /// 点水：三个微调版本。
    static func touchNames(touch: String) -> [String] { ["a", "b", "c"].map { "pond_touch_\(touch)_\($0)" } }
    /// 鱼吃字：合成·轻啵 / 跟随入水（入水所选声音的 +5/+7 半音短版）/ 点水素材 B1–B6（高调的 b 版和原调 a 版轮换）。
    static func eatNames(eat: String, impact: String) -> [String] {
        switch eat {
        case "blip": return ["pond_eat_blip_a", "pond_eat_blip_b"]
        case "follow": return ["pond_eat_\(impact)_a", "pond_eat_\(impact)_b"]
        default: return ["pond_touch_\(eat)_b", "pond_touch_\(eat)_a"]
        }
    }
    static func swishName(swish: String) -> String { "pond_swish_\(swish)" }
    static func ambienceName(_ amb: String) -> String? { amb == "off" ? nil : "pond_amb_\(amb)" }

    /// 选中某个选项时它依赖的全部素材（切换时预加载、测试逐项检查）。
    static func resourceNames(slot: PondSFXSlot, id: String, impact: String = PondSFXSlot.impact.defaultID) -> [String] {
        switch slot {
        case .impact: return splashNames(impact: id)
        case .touch: return touchNames(touch: id)
        case .swish: return [swishName(swish: id)]
        case .eat: return eatNames(eat: id, impact: impact)
        case .ambience: return ambienceName(id).map { [$0] } ?? []
        }
    }

    /// 目录里出现过的全部素材名（App/Resources/Sounds 应该刚好有这些 .caf，测试逐个核对）。
    static var allNames: [String] {
        var s = Set<String>()
        let impacts = PondSFXSlot.impact.options.map(\.id)
        for slot in PondSFXSlot.allCases {
            for o in slot.options {
                if slot == .eat { for imp in impacts { s.formUnion(resourceNames(slot: slot, id: o.id, impact: imp)) } }
                else { s.formUnion(resourceNames(slot: slot, id: o.id)) }
            }
        }
        return s.sorted()
    }
}

/// 当前选择（五个槽位）。设置页写 UserDefaults，这里读出来、算出要播哪些素材。纯逻辑，可离线测试。
struct PondSFXSelection: Equatable {
    var impact = PondSFXSlot.impact.defaultID
    var touch = PondSFXSlot.touch.defaultID
    var swish = PondSFXSlot.swish.defaultID
    var eat = PondSFXSlot.eat.defaultID
    var ambience = PondSFXSlot.ambience.defaultID

    init() {}
    init(defaults d: UserDefaults) {
        impact = PondSFXSlot.impact.resolve(d.string(forKey: PondSFXSlot.impact.storageKey))
        touch = PondSFXSlot.touch.resolve(d.string(forKey: PondSFXSlot.touch.storageKey))
        swish = PondSFXSlot.swish.resolve(d.string(forKey: PondSFXSlot.swish.storageKey))
        eat = PondSFXSlot.eat.resolve(d.string(forKey: PondSFXSlot.eat.storageKey))
        ambience = PondSFXSlot.ambience.resolve(d.string(forKey: PondSFXSlot.ambience.storageKey))
    }

    var splashNames: [String] { PondSFXCatalog.splashNames(impact: impact) }
    var touchNames: [String] { PondSFXCatalog.touchNames(touch: touch) }
    var eatNames: [String] { PondSFXCatalog.eatNames(eat: eat, impact: impact) }
    var swishName: String { PondSFXCatalog.swishName(swish: swish) }
    var ambienceName: String? { PondSFXCatalog.ambienceName(ambience) }

    /// 这套选择要用到的全部素材（切换时预加载，免得第一声卡一下）。
    var allNames: [String] { splashNames + touchNames + eatNames + [swishName] + (ambienceName.map { [$0] } ?? []) }
}

// MARK: - 选样

enum PondSFXBank {
    static let tierCount = 4

    /// 字号 → 基准档
    static func splashBase(size: Float) -> Int { size < 27 ? 0 : size < 40 ? 1 : size < 54 ? 2 : 3 }

    /// 在基准档上下浮一档挑一个版本（偏向基准档）；尽量不和上一次相同。roll 0…1。
    static func splashIndex(size: Float, roll: Float, last: Int?) -> Int {
        let base = splashBase(size: size)
        let cand = [base, base - 1, base, base + 1].map { min(max($0, 0), tierCount - 1) }
        var i = cand[min(Int(pondClamp(roll) * Float(cand.count)), cand.count - 1)]
        if i == last, let alt = cand.first(where: { $0 != last }) { i = alt }
        return i
    }
}

// MARK: - 声像与总音量

enum PondSFXMix {
    /// 声像：x 0…1 → -0.8…0.8（AVAudioMixing.pan 范围 -1…1，不贴死一边）。
    static func panValue(_ x: Float) -> Float { (pondClamp(x) * 0.8 + 0.1) * 2 - 1 }

    /// 音量滑条 0…1 → 总增益。默认 0.5 ≈ 0.35，垫在音乐底下。睡眠柔化时再减半（softness=1 → ×0.5）。
    static func masterGain(volume: Float, softness: Float = 0) -> Float {
        powf(pondClamp(volume), 1.5) * (1 - 0.5 * pondClamp(softness))
    }

    /// 睡眠柔化：低通截止频率（Hz）。0 = 基本全开，1 = 1.2kHz 闷闷的。
    static func softnessCutoff(_ softness: Float) -> Float {
        let s = pondClamp(softness)
        return 20000 * powf(1200 / 20000, s)
    }
}

// MARK: - 划水包络

/// 划水循环的音量包络（纯逻辑，时间由调用方传入）。
/// 手指一碰水面（第一个 drag 事件）音量立刻是 `startLevel`（不为零，一碰就能听到），之后随速度平滑变化（~60ms）；
/// 手指抬起（超过 0.12s 没有 drag 事件）→ 0.4s 线性淡出到 0。不区分点一下还是连续滑动：来一个 drag 就响。
struct PondSwishEnvelope {
    var holdAfterDrag: Double = 0.12
    var fadeOut: Double = 0.4
    private(set) var level: Float = 0
    private var target: Float = 0
    private var lastDrag: Double = -1
    private var fadeStartLevel: Float = 0
    private var fadeStart: Double?

    /// 起始音量，也是速度为 0 时的底：一碰就能听到。
    static let startLevel: Float = 0.2

    /// 划动速度（池边长 / 秒）→ 目标音量（startLevel … 0.9）。
    static func gain(forSpeed speed: Float) -> Float { startLevel + (0.9 - startLevel) * powf(pondClamp(speed / 1.4), 0.7) }

    mutating func drag(speed: Float, now: Double) {
        if level <= 0.002 { level = Self.startLevel }   // 新的一划：不从 0 爬，第一个事件就有声
        target = Self.gain(forSpeed: speed)
        lastDrag = now
        fadeStart = nil
    }

    /// 推进 dt 秒，返回当前音量。
    @discardableResult
    mutating func tick(now: Double, dt: Double) -> Float {
        if lastDrag >= 0, now - lastDrag <= holdAfterDrag {
            level += (target - level) * Float(1 - exp(-dt / 0.06))
        } else if level > 0 {
            if fadeStart == nil { fadeStart = now; fadeStartLevel = level }
            let p = Float((now - fadeStart!) / fadeOut)
            level = p >= 1 ? 0 : fadeStartLevel * (1 - p)
        }
        return level
    }

    var isActive: Bool { level > 0.002 }

    /// 手指已抬起（超过保持时间没有 drag）且音量已淡干净 → 可以停播放器。刚开始划、音量还没爬起来时不算 idle。
    func isIdle(now: Double) -> Bool { level <= 0.002 && (lastDrag < 0 || now - lastDrag > holdAfterDrag) }
}
