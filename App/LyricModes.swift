import PondKit
import SwiftUI

/// 歌词播放方式（设置里切换）。
enum LyricMode: String, CaseIterable, Identifiable {
    /// 盖板：顶部一块透明容器盖在鱼池上（无衬底），只显示歌词，唱完的字掉进池子；样式换模板
    case lid
    /// 空中坠落：一行字飞进来、逐字点亮，唱完一个个坠进池子，鱼来吃
    case fall
    /// 卡拉OK：一行居中，唱到哪个字染到哪个字，下一句小字预告
    case karaoke
    /// 滚动歌词：多行，当前行大而亮，上下行渐隐，换行平滑滚动
    case scroll
    /// 水面漂字：不经过空中，开唱时字直接浮在水面上漂，鱼来吃
    case float
    /// 不显示歌词：纯鱼池
    case off

    var id: String { rawValue }
    var name: String {
        switch self {
        case .lid: "顶部歌词"
        case .fall: "空中坠落"
        case .karaoke: "卡拉OK逐字"
        case .scroll: "滚动歌词"
        case .float: "水面漂字"
        case .off: "不显示"
        }
    }
    var detail: String {
        switch self {
        case .lid: "顶部只显示歌词（无衬底），下拉展开，唱完的字掉进池子"
        case .fall: "字从空中飞入、逐字点亮，唱完坠入池中被鱼吃掉"
        case .karaoke: "单行居中，唱到哪染到哪，下方预告下一句"
        case .scroll: "多行滚动，当前句放大高亮，上下句渐隐"
        case .float: "开唱时字直接浮上水面，随波漂动被鱼吃掉"
        case .off: "只看鱼池"
        }
    }
}

/// 全屏鱼池时歌词下面的衬底：池底卵石和鱼的花纹太碎，字直接压上去会乱。
enum LyricBacking: String, CaseIterable, Identifiable {
    /// 水雾：歌词那一带水面压暗、降饱和，上下羽化，看起来像一层薄雾
    case mist
    /// 毛玻璃：歌词那一带把下面的池子模糊掉
    case glass
    /// 不加：字直接压在池子上（只靠字的暗描边）
    case none

    var id: String { rawValue }
    var name: String {
        switch self {
        case .mist: "水雾带"
        case .glass: "毛玻璃带"
        case .none: "不加衬底"
        }
    }
}

struct LyricBackdrop: View {
    let style: LyricBacking
    let band: CGRect
    let size: CGSize

    var body: some View {
        let pad = band.height * 0.45
        let rect = band.insetBy(dx: 0, dy: -pad)
        // 上下羽化的遮罩
        let feather = LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.32),
            .init(color: .black, location: 0.68),
            .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom)
        Group {
            switch style {
            case .mist:
                ZStack {
                    Color(red: 0.02, green: 0.07, blue: 0.09).opacity(0.62)
                    Color.white.opacity(0.035)
                }
            case .glass:
                Rectangle().fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.28))
            case .none:
                Color.clear
            }
        }
        .frame(width: rect.width, height: rect.height)
        .mask(feather)
        .offset(x: rect.minX, y: rect.minY)
        .allowsHitTesting(false)
    }
}

// MARK: - 卡拉OK / 滚动

/// 当前句：开唱前 0.25 秒就算换到这一句
private func currentIndex(_ lines: [LyricLine], _ t: Double) -> Int? {
    lines.lastIndex(where: { $0.start - 0.25 <= t })
}

/// 这一句唱到哪：0…1（按到下一句开唱的时长，留 0.3 秒余量）
private func singProgress(_ lines: [LyricLine], _ i: Int, _ t: Double) -> Double {
    let l = lines[i]
    if !l.words.isEmpty { return l.progress(at: t) }
    let next = i + 1 < lines.count ? lines[i + 1].start : l.end + 2
    let dur = max(0.6, (next - l.start) - 0.3)
    return min(max((t - l.start) / dur, 0), 1)
}

struct LineLyrics: View {
    let mode: LyricMode
    @ObservedObject var player: SongPlayer
    let font: String
    let band: CGRect
    let size: CGSize
    /// 设置里「显示翻译」：开了在原句下加一行小字翻译
    @AppStorage("lyricTrans") private var showTrans = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.animating)) { tl in
            let _ = tl.date
            let t = player.currentTime
            Group {
                if mode == .karaoke { karaoke(t) } else { scroll(t) }
            }
            .frame(width: band.width, height: band.height)
            .offset(x: band.minX, y: band.minY)
        }
        .allowsHitTesting(false)
    }

    // 卡拉OK：一行居中，亮色从左往右染过去
    @ViewBuilder
    private func karaoke(_ t: Double) -> some View {
        let lines = player.lines
        if let i = currentIndex(lines, t) {
            let p = singProgress(lines, i, t)
            let fs = min(54, band.width * 0.88 / CGFloat(max(lines[i].text.count, 1)) / 1.02)
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    KaraokeText(text: lines[i].text, font: font, size: fs, progress: p)
                    if showTrans, let tr = lines[i].translation {
                        TransText(text: tr, size: max(13, fs * 0.42), opacity: 0.82)
                    }
                }
                .id(lines[i].id)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 16)),
                                        removal: .opacity.combined(with: .offset(y: -16))))
                if i + 1 < lines.count {
                    Text(lines[i + 1].text)
                        .font(.custom(font, size: fs * 0.52))
                        .foregroundStyle(.white.opacity(0.42))
                        .shadow(color: .black.opacity(0.6), radius: 3)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .id(lines[i + 1].id)
                }
            }
            .animation(.easeOut(duration: 0.35), value: lines[i].id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // 滚动：当前行在中间，上下各两行，按行号平滑滚动
    @ViewBuilder
    private func scroll(_ t: Double) -> some View {
        let lines = player.lines
        let i = currentIndex(lines, t) ?? -1
        let trans = showTrans && lines.contains { $0.translation != nil }
        let rowH = max(band.height / (trans ? 4 : 5), trans ? 56 : 40)
        let fs = min(40, rowH * (trans ? 0.46 : 0.62))
        ZStack {
            // 没歌词时 lines 为空，0...-1 会崩：给空区间
            ForEach(lines.isEmpty ? [] : Array(max(0, i - 3)...min(lines.count - 1, max(i + 3, 0))), id: \.self) { k in
                let d = CGFloat(k - i)
                let active = k == i
                VStack(spacing: 4) {
                    Group {
                        if active {
                            KaraokeText(text: lines[k].text, font: font, size: fs, progress: singProgress(lines, k, t))
                        } else {
                            Text(lines[k].text)
                                .font(.custom(font, size: fs))
                                .foregroundStyle(.white.opacity(0.5))
                                .shadow(color: .black.opacity(0.6), radius: 3)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.5)
                    if trans, let tr = lines[k].translation {
                        TransText(text: tr, size: max(12, fs * 0.46), opacity: active ? 0.82 : 0.45)
                    }
                }
                .frame(width: band.width * 0.9)
                .scaleEffect(active ? 1 : 0.8)
                .opacity(max(0, 1 - Double(abs(d)) * 0.34))
                .blur(radius: active ? 0 : abs(d) * 0.8)
                .offset(y: d * rowH)
            }
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: i)
        .frame(width: band.width, height: band.height)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                     .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}

/// 原句下面那行小字翻译：系统字体（毛笔字写外文不好看），半透明白 + 暗描边
private struct TransText: View {
    let text: String
    let size: CGFloat
    let opacity: Double

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white.opacity(opacity))
            .shadow(color: .black.opacity(0.7), radius: 3)
            .lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// 逐字染色：底层半透明白，上层亮白 + 暖光，用从左往右的遮罩露出唱过的部分
struct KaraokeText: View {
    let text: String
    let font: String
    let size: CGFloat
    let progress: Double
    /// 字色取自封面主色；nil = 白字
    @Environment(\.lyricInk) private var ink

    var body: some View {
        let base = Text(text).font(.custom(font, size: size))
        let color = ink.map { Color($0.main) } ?? .white
        base.foregroundStyle(color.opacity(0.62))
            .shadow(color: .black.opacity(0.7), radius: 4)
            .overlay {
                base.foregroundStyle(color)
                    .mask {
                        GeometryReader { g in
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .black, location: max(0, progress - 0.02)),
                                                   .init(color: .clear, location: min(1, progress + 0.02))],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: g.size.width)
                        }
                    }
                    // 辉光加在遮罩之后：先加会被遮罩裁成一个矩形色块
                    .shadow(color: (ink.map { Color($0.main) } ?? Color(red: 1, green: 0.86, blue: 0.6)).opacity(0.7), radius: 8)
            }
            .lineLimit(1).minimumScaleFactor(0.5)
            .legibleHalo(base, size: size)
    }
}

extension View {
    /// 字底下的局部虚化：贴着这行字铺一小片毛玻璃 + 压暗，四边羽化到透明，
    /// 池底花纹在字后面糊开，笔画就不会和卵石搅在一起。只跟着字走，不是整条底色。
    /// 设置里「字体背景」关掉 = 不垫。
    func legibleHalo(_ shape: Text, size: CGFloat) -> some View {
        modifier(LegibleHalo(size: size))
    }
}

private struct LegibleHalo: ViewModifier {
    let size: CGFloat
    @AppStorage("lyricHalo") private var on = true
    func body(content: Content) -> some View {
        content.background {
            if on {
                ZStack {
                    Rectangle().fill(.thinMaterial)
                    Color.black.opacity(0.38)
                }
                .padding(.horizontal, -size * 0.9)
                .padding(.vertical, -size * 0.55)
                .mask {
                    RoundedRectangle(cornerRadius: size * 0.6, style: .continuous)
                        .padding(.horizontal, -size * 0.45)
                        .padding(.vertical, -size * 0.18)
                        .blur(radius: size * 0.35)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

/// 封面颜料：封面缩到 24×24（等于重度虚化），每个像素提亮 + 提饱和，保证压在鱼池上也读得出来。
/// 文字把整张小图拉伸铺满 → 一行字从左到右带着封面的色块渐变。
final class CoverInkImage {
    let image: UIImage
    let glow: UIColor
    /// 封面主色（纯色字用）
    let main: UIColor
    private let columns: [UIColor]

    init?(url: URL) {
        guard let src = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: n, height: n))
        var cols = [(CGFloat, CGFloat, CGFloat)](repeating: (0, 0, 0), count: n)
        // 主色：色相分 12 格，按「饱和度 × 亮度」加权投票，取票最多那格的平均色
        var bins = [(w: CGFloat, h: CGFloat, s: CGFloat)](repeating: (0, 0, 0), count: 12)
        var sum: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        for i in 0..<(n * n) {
            let c = UIColor(red: CGFloat(px[i * 4]) / 255, green: CGFloat(px[i * 4 + 1]) / 255,
                            blue: CGFloat(px[i * 4 + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            if sat > 0.2 && b > 0.2 {
                let k = min(11, Int(h * 12)), w = sat * b
                bins[k].w += w; bins[k].h += h * w; bins[k].s += sat * w
            }
            let o = UIColor(hue: h, saturation: min(1, sat * 1.25) * 0.85, brightness: max(0.82, min(1, b * 1.35)), alpha: 1)
            var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
            o.getRed(&r, green: &g, blue: &bl, alpha: &a)
            px[i * 4] = UInt8(r * 255); px[i * 4 + 1] = UInt8(g * 255); px[i * 4 + 2] = UInt8(bl * 255); px[i * 4 + 3] = 255
            let x = i % n
            cols[x].0 += r; cols[x].1 += g; cols[x].2 += bl
            sum.0 += r; sum.1 += g; sum.2 += bl
        }
        if let best = bins.max(by: { $0.w < $1.w }), best.w > CGFloat(n * n) * 0.02 {
            // 纯色、够亮、饱和度收在 0.35…0.75：压在鱼池上读得出来，又不刺眼
            main = UIColor(hue: best.h / best.w, saturation: min(0.75, max(0.35, best.s / best.w)), brightness: 1, alpha: 1)
        } else {
            main = UIColor(white: 0.96, alpha: 1)   // 黑白 / 灰封面：白字
        }
        guard let out = ctx.makeImage() else { return nil }
        image = UIImage(cgImage: out)
        let k = CGFloat(n)
        columns = cols.map { UIColor(red: $0.0 / k, green: $0.1 / k, blue: $0.2 / k, alpha: 1) }
        glow = UIColor(red: sum.0 / (k * k), green: sum.1 / (k * k), blue: sum.2 / (k * k), alpha: 1)
    }

    /// 横向 0…1 处的颜色（落字用）
    func color(at f: CGFloat) -> Color {
        Color(columns[max(0, min(columns.count - 1, Int(f * CGFloat(columns.count))))])
    }
}

@MainActor
enum CoverInk {
    private static var url: URL?
    private static var cached: CoverInkImage?
    static func ink(for u: URL?) -> CoverInkImage? {
        if u != url { url = u; cached = u.flatMap(CoverInkImage.init(url:)) }
        return cached
    }
}

private struct LyricInkKey: EnvironmentKey { static let defaultValue: CoverInkImage? = nil }
extension EnvironmentValues {
    var lyricInk: CoverInkImage? {
        get { self[LyricInkKey.self] }
        set { self[LyricInkKey.self] = newValue }
    }
}

// MARK: - 水面漂字

/// 每句开唱时，把整句字放到水面上（只放一次）。拖进度时已经过去的句子不补放。
@MainActor
final class FloatLyrics {
    private var placed = Set<Int>()
    private var lastT: Double = -10

    func tick(t: Double, lines: [LyricLine], stage: SkyLyrics.Stage, controller: PondController) {
        if abs(t - lastT) > 1.0 {
            placed = Set(lines.filter { $0.start < t - 0.5 }.map(\.id))
        }
        lastT = t
        for l in lines where !placed.contains(l.id) && t >= l.start - 0.1 && t < l.start + 1 {
            placed.insert(l.id)
            let chars = Array(l.text).map(String.init)
            let p = stage.pond
            let fs: CGFloat = min(46, p.width * 0.86 / CGFloat(max(chars.count, 1)))
            let span = fs * CGFloat(chars.count)
            // 折叠：池子中上部；全屏：歌词带那一行
            let y = stage.fold ? p.height * 0.32 : p.height * 0.30
            for (k, c) in chars.enumerated() where c != " " {
                let x = p.width / 2 - span / 2 + (CGFloat(k) + 0.5) * fs
                let jitter = CGFloat((k * 37 + l.id * 11) % 13) - 6
                controller.land(c, at: CGPoint(x: x, y: y + jitter), fontSize: Float(fs), font: stage.font,
                                rotation: Float((k * 29 + l.id) % 11 - 5) * 0.03)
            }
        }
    }
}
