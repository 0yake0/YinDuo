import os
import PondKit
import SwiftUI
import UIKit

// MARK: - 歌词盖板
//
// 贴着屏幕上沿、左右顶满的一块透明容器，盖在鱼池顶部。衬底已删：
// 不加玻璃、不加虚化，歌词和封面信息直接压在鱼池上，靠字下毛玻璃和暗影保清晰。
// - 收起：只显示歌词；
// - 往下拉 / 点歌词：盖板跟着手指往下盖住更多水面；
// - 唱完一句，字从盖板下沿掉进鱼池（LidDropper，所有模板共用）。
//
// 盖板只管「容器」：大小、手势、落字；歌词怎么画交给模板（LyricTemplate），新样式 = 新增一个模板。

/// 盖板状态（根视图持有：落字要知道盖板此刻多大）。
struct LidState: Equatable {
    var open = false
    /// 手指拖动量（向下为正）。
    var drag: CGFloat = 0
}

/// 盖板几何：根视图和盖板本身用同一套算法，落字起点才对得上。
struct LidGeometry: Equatable {
    let size: CGSize
    let state: LidState
    /// 上沿留给前置摄像头 / 灵动岛的高度（= 系统安全区顶部）。
    let topInset: CGFloat
    /// 这首歌最长一句歌词按 maxFont 排出来的宽度（收起时玻璃按它定宽，整首歌不变，不会一句一跳）。
    var lyricW: CGFloat = 300
    /// 外屏的前置摄像头开孔（屏幕坐标）；内屏没有 = nil
    var camera: CGRect? = nil
    /// 半折叠：盖板自动拉到折痕（= 上半屏高度），不能再拖
    var foldH: CGFloat? = nil
    /// 半折叠 + 封面流：歌词放在两侧专辑让开后的中间空档里（播放态），只放当前一句
    var flowLyric = false

    @MainActor static var systemTop: CGFloat {
        let w = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return max(24, w?.safeAreaInsets.top ?? 30)
    }
    static let maxFont: CGFloat = 30
    /// 铺满顶部：上两角贴屏幕圆角，下两角用同一个圆角，收起高度 = 2 × 屏幕圆角（上下圆弧对称）。
    var screenRadius: CGFloat = 55

    /// 屏幕圆角（与胶囊用的 ScreenCornerReader 同一来源）
    @MainActor static var systemCorner: CGFloat {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        let key = ["_display", "Corner", "Radius"].joined()
        return (screen?.value(forKey: key) as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 55
    }
    var cornerR: CGFloat { screenRadius }
    /// 外屏：摄像头在右边 → 屏幕左侧是直角边（铰链那侧），玻璃左下角也做直角；反之亦然
    var squareLeft: Bool { camera.map { $0.midX > size.width / 2 } ?? false }
    var squareRight: Bool { camera.map { $0.midX <= size.width / 2 } ?? false }
    /// 收起时歌词那一行的中心：内屏 = 屏幕圆角处；外屏 = 和摄像头同一水平线
    var lyricY: CGFloat { camera?.midY ?? screenRadius }
    /// 外屏摄像头那侧的下圆角：圆心放在摄像头中心，半径 = 摄像头到屏幕侧边的距离 →
    /// 圆弧和摄像头开孔同心，开孔四周一圈等宽，和屏幕上角的圆弧也基本同心。
    var cameraR: CGFloat? {
        camera.map { $0.midX > size.width / 2 ? size.width - $0.midX : $0.midX }
    }
    /// 收起高度：外屏 = 摄像头中心 + 同心圆角半径（下沿圆弧刚好绕着摄像头）；内屏 = 上下对称
    var peekH: CGFloat {
        if let c = camera, let r = cameraR { return c.midY + r }
        return lyricY * 2
    }
    /// 半折叠时下沿就是折痕，一条直线，不倒角
    var bottomLeftR: CGFloat { foldH != nil || squareLeft ? 0 : (camera != nil ? cameraR ?? cornerR : cornerR) }
    var bottomRightR: CGFloat { foldH != nil || squareRight ? 0 : (camera != nil ? cameraR ?? cornerR : cornerR) }
    /// 拉开 = 在歌词那一行下面再长出一块详情（封面 + 歌名歌手专辑），歌词位置不动
    var openH: CGFloat { foldH ?? (detailTop + detailH + 18) }
    /// 详情区上沿：歌词行下面
    var detailTop: CGFloat { lyricY + 30 }
    /// 拉开后上面详情区的高度（封面 + 歌名歌手）。
    var detailH: CGFloat {
        if let f = foldH { return max(120, min(size.width * 0.42, f - detailTop - 44)) }
        return min(170, size.width * 0.34)
    }
    var restH: CGFloat { state.open ? openH : peekH }
    var height: CGFloat {
        if let f = foldH { return f }
        return min(size.height * 0.62, max(peekH - 20, restH + state.drag))
    }
    /// 0 = 收起，1 = 拉开
    var openness: CGFloat { max(0, min(1, (height - peekH) / (openH - peekH))) }
    /// 盖板在屏幕上的位置：顶、左、右贴屏幕边
    var rect: CGRect { CGRect(x: 0, y: 0, width: size.width, height: height) }
    /// 收起时歌词那一行能用的横向区间：两头让开圆角；外屏再让开摄像头（留 14pt）
    var peekSpan: ClosedRange<CGFloat> {
        let edge = cornerR * 0.7
        var lo = squareLeft ? 20 : edge, hi = size.width - (squareRight ? 20 : edge)
        if let c = camera {
            if c.midX > size.width / 2 { hi = min(hi, c.minX - 14) } else { lo = max(lo, c.maxX + 14) }
        }
        return lo...max(lo + 80, hi)
    }
    /// 歌词可用宽度
    var lyricWidth: CGFloat {
        let peek = peekSpan.upperBound - peekSpan.lowerBound
        return peek
    }
    /// 当前句中心：收起时在可用区间正中、与摄像头齐平；拉开时居中、在详情下方。
    var focus: CGPoint {
        let peekX = (peekSpan.lowerBound + peekSpan.upperBound) / 2
        if let f = foldH {
            if flowLyric {
                // 播放态不再有信息条：歌词 + 后两句整块往下，用到折痕
                let r = FoldFlowLayout.lyricSlot(width: size.width, foldH: f)
                // 听歌模式：歌词就在歌名歌手下面
                if FoldFlowLayout.stage { return CGPoint(x: r.midX, y: r.minY + 34) }
                return CGPoint(x: r.midX, y: FoldFlowModeRules.lyricFocusY(slotTop: r.minY, slotMid: r.midY, foldH: f))
            }
            return CGPoint(x: size.width / 2, y: (lyricY + f - Self.foldStripH) / 2)
        }
        return CGPoint(x: peekX, y: lyricY)   // 拉不拉开都在原位
    }
    /// 一句歌词的字号：一行放得下。
    func fontSize(_ text: String, font: String) -> CGFloat {
        if let f = foldH {
            // 封面流播放态：只能用两侧专辑之间那条空档，字不压到封面上
            let w = flowLyric ? FoldFlowLayout.lyricSlot(width: size.width, foldH: f).width : size.width - 56
            return LyricMetrics.fit(text, font: font, maxSize: 44, width: w)
        }
        return LyricMetrics.fit(text, font: font, maxSize: Self.maxFont, width: lyricWidth)
    }
    /// 半折叠后两句的宽度：封面流只能用两侧专辑之间的空档
    var nextLineWidth: CGFloat {
        if let f = foldH, flowLyric { return FoldFlowLayout.lyricSlot(width: size.width, foldH: f).width }
        return size.width - 56
    }
    /// 半折叠：贴着折痕的那条「正在播放」信息条高度
    static let foldStripH: CGFloat = 96
    /// 拉开后详情区那张封面（完全拉开时，屏幕坐标）。水底封面就沉到这个位置。
    var detailCoverRect: CGRect { CGRect(x: Self.detailPadX, y: detailTop, width: detailH, height: detailH) }
    static let detailPadX: CGFloat = 24
    static let detailCoverRadius: CGFloat = 14
}

enum LyricMetrics {
    /// 一行放得下的字号（量真实字宽，不靠 minimumScaleFactor —— 落字要算每个字的位置）。
    static func fit(_ text: String, font: String, maxSize: CGFloat, width: CGFloat) -> CGFloat {
        let w = widths(text, font: font, size: maxSize).reduce(0, +)
        return w <= width ? maxSize : max(14, floor(maxSize * width / max(w, 1)))
    }

    /// 量字宽很贵（建 UIFont + CoreText 排版），落字/字号每帧都要用 → 按 文本+字体+字号 缓存
    private static let widthCache = OSAllocatedUnfairLock(initialState: [String: [CGFloat]]())
    static func widths(_ text: String, font: String, size: CGFloat) -> [CGFloat] {
        let key = font + "|" + String(Double(size)) + "|" + text
        if let w = widthCache.withLock({ $0[key] }) { return w }
        let f = UIFont(name: font, size: size) ?? .systemFont(ofSize: size)
        let w = text.map { (String($0) as NSString).size(withAttributes: [.font: f]).width }
        widthCache.withLock {
            if $0.count > 4000 { $0.removeAll() }
            $0[key] = w
        }
        return w
    }
}

// MARK: - 模板

enum LidPhase { case peek, open, stage }

/// 模板拿到的全部数据。模板只管画，不管时间轴和落字。
struct LyricContext {
    let lines: [LyricLine]
    let t: Double
    /// 正在唱的句（开唱前 0.25 秒算起，到这句「唱完」开始落水为止）。
    let current: Int?
    /// 下一句（current 落水后、下一句开唱前，模板可以先淡淡地预告）。
    let upcoming: Int?
    /// current 唱到哪：0…1
    let progress: Double
    /// 舞台句「顶上来」的进度：0 = 还在下一行的位置，1 = 到位（上一句落水那一刻从 0 开始）
    let rise: Double
    let phase: LidPhase
    /// 0 = 收起，1 = 拉开
    let openness: CGFloat
    let size: CGSize
    /// 当前句必须画在这里（落字从这儿起飞）。
    let focus: CGPoint
    let font: String
    let fontSize: (String) -> CGFloat
}

struct LyricTemplate: Identifiable {
    let id: String
    let name: String
    let detail: String
    let render: @MainActor (LyricContext) -> AnyView
}

/// 模板登记表：新增样式 = 写一个 View + 在这里加一行。
enum LyricTemplates {
    static let all: [LyricTemplate] = [
        LyricTemplate(id: "karaoke", name: "卡拉OK逐字", detail: "一行居中，唱到哪个字亮到哪个字") { AnyView(KaraokeLid(ctx: $0)) },
        LyricTemplate(id: "scroll", name: "滚动歌词", detail: "当前句放大，上下句淡淡露出") { AnyView(ScrollLid(ctx: $0)) },
    ]
    static func find(_ id: String) -> LyricTemplate { all.first { $0.id == id } ?? all[0] }
}

extension LyricContext {
    static func make(lines: [LyricLine], t: Double, geo: LidGeometry, font: String) -> LyricContext {
        // 舞台上的那一句 = 第一句还没落水的；还没到开唱 = 预告
        let stage = lines.firstIndex { t < $0.end }
        let cur = stage.flatMap { lines[$0].start - 0.25 <= t ? $0 : nil }
        let nextIdx = cur == nil ? stage : nil
        let p = cur.map { lines[$0].progress(at: t) } ?? 0
        // 上一句开始落水那一刻，这一句从下面顶上来（0.55 秒缓出）
        var rise = 1.0
        if let k = stage {
            let from = k > 0 ? lines[k - 1].end : lines[k].start - 0.85
            let x = min(max((t - from) / 0.55, 0), 1)
            rise = 1 - pow(1 - x, 3)
        }
        return LyricContext(lines: lines, t: t, current: cur, upcoming: nextIdx, progress: p, rise: rise,
                            phase: geo.foldH != nil ? .stage : geo.openness > 0.5 ? .open : .peek, openness: geo.openness, size: geo.rect.size,
                            focus: geo.focus, font: font, fontSize: { geo.fontSize($0, font: font) })
    }
}

/// 卡拉OK：当前句在焦点处逐字点亮；拉开时下面再露出后面两句。
struct KaraokeLid: View {
    let ctx: LyricContext
    /// 设置里「显示翻译」：开了在当前句下面挂一行小字翻译（有翻译的歌才有）
    @AppStorage("lyricTrans") private var showTrans = false
    /// 半折叠时下一句就排在焦点下方 62pt（后两句第一行），从那儿顶上来；
    /// 其他时候下面没有排队的句子，就从下方一行高处浮上来
    private var riseFrom: CGFloat { ctx.phase == .stage ? 62 : ctx.fontSize("字") * 1.1 }

    var body: some View {
        ZStack {
            if let k = ctx.current ?? ctx.upcoming {
                let text = ctx.lines[k].text
                let e = CGFloat(ctx.rise)
                let small: CGFloat = ctx.phase == .stage ? 0.55 : 0.8
                KaraokeText(text: text, font: ctx.font, size: ctx.fontSize(text),
                            progress: ctx.current == nil ? 0 : ctx.progress)
                    .fixedSize()
                    .scaleEffect(small + (1 - small) * e)
                    .opacity(ctx.phase == .stage ? 0.5 + 0.5 * Double(e) : Double(e))
                    .position(x: ctx.focus.x, y: ctx.focus.y + riseFrom * (1 - e))
                if showTrans, let tr = ctx.lines[k].translation {
                    let fs = ctx.fontSize(text)
                    Text(tr)
                        .font(.system(size: max(12, fs * 0.42), weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .shadow(color: .black.opacity(0.7), radius: 3)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: ctx.size.width - 40)
                        .opacity(Double(e))
                        .position(x: ctx.focus.x, y: ctx.focus.y + fs * 0.82 + riseFrom * (1 - e))
                }
            }
        }
        .frame(width: ctx.size.width, height: ctx.size.height)
    }
}

/// 滚动：当前句在焦点，上下句按行距排开，玻璃收起时上下句被边缘淡出。
struct ScrollLid: View {
    let ctx: LyricContext
    var body: some View {
        let i = ctx.current ?? ((ctx.upcoming ?? 0) - 1)
        let rowH: CGFloat = 46
        ZStack {
            ForEach(max(0, i - 4)...max(0, min(ctx.lines.count - 1, i + 8)), id: \.self) { k in
                if ctx.lines.indices.contains(k) {
                    let text = ctx.lines[k].text
                    let fs = ctx.fontSize(text) * 0.8
                    let active = k == ctx.current
                    Group {
                        if active {
                            KaraokeText(text: text, font: ctx.font, size: fs, progress: ctx.progress)
                        } else {
                            Text(text).font(.custom(ctx.font, size: fs))
                                .foregroundStyle(.white.opacity(k < i ? 0.25 : 0.5))
                                .lineLimit(1).minimumScaleFactor(0.5)
                        }
                    }
                    .fixedSize()
                    .scaleEffect(active ? 1.15 : 0.9)
                    .opacity(k == i && ctx.current == nil ? 0 : 1)   // 这句正在落水
                    .position(x: ctx.focus.x, y: ctx.focus.y + CGFloat(k - i) * rowH)
                }
            }
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: i)
        .frame(width: ctx.size.width, height: ctx.size.height)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .black, location: min(0.45, ctx.focus.y * 0.55 / max(ctx.size.height, 1))),
                                     .init(color: .black, location: 0.82),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}

// MARK: - 盖板视图

struct LyricLid: View {
    @ObservedObject var player: SongPlayer
    @Binding var state: LidState
    let size: CGSize
    let font: String
    let templateID: String
    let topInset: CGFloat
    let lyricW: CGFloat
    let camera: CGRect?
    var foldH: CGFloat? = nil
    /// 展开时捞出来的 CD 架：直接用半折叠这整块上半屏，样式固定封面流
    var forceFlow = false
    @AppStorage("lyricInk") private var inkOn = true
    @AppStorage("foldCover") private var foldCoverStored: FoldCoverStyle = .whole
    private var foldCover: FoldCoverStyle {
        get { forceFlow ? .flow : foldCoverStored }
        nonmutating set { if !forceFlow { foldCoverStored = newValue } }
    }
    @AppStorage("lyricHalo") private var foldLyricHalo = true
    @State private var screenRadius: CGFloat = 55
    @State private var foldNotice: FoldNotice?
    /// 半折叠左右滑换封面：封面卡片跟手的水平位移（0 = 静止）
    @State private var foldSwipeX: CGFloat = 0
    /// 跟进的相邻卡在哪边：+1 = 下一张从右边进（左滑），-1 = 上一张从左边进，0 = 没有；弹回/翻页动画结束才清
    @State private var foldSwipeSide = 0
    /// 这一次拖动的方向锁：nil = 还没定，true = 横向（跟手），false = 竖向（不理）
    @State private var foldSwipeAxis: Bool?
    /// 翻页动画进行中：期间不接新的拖动，免得两次翻页叠在一起
    @State private var foldSwipeBusy = false
    @GestureState private var foldSwipeDragging = false
    /// 封面流：这一把拖动是在封面上切歌（true），还是在底下信息条上换样式（false）
    @State private var flowSwipeSongs = false
    /// 封面流跟手的横向位移（切歌用，和换样式的 foldSwipeX 分开）
    @State private var flowDragX: CGFloat = 0
    /// 封面流中间那张翻了几圈（奇数 = 背面朝外）
    @State private var flowTurns: CGFloat = 0
    /// 封面流这一把拖动归哪种（方向锁定时定下来，nil = 还没定）
    @State private var flowIntent: FoldFlowModeRules.DragIntent?
    /// 浏览态往下按中间那张：手指往下走了多少（pt）
    @State private var flowDropY: CGFloat = 0
    /// 回播放态时光标不在正在放的那首：先按「还停在光标那张」摆，再弹回正在放的那首（几张）
    @State private var flowRecenter: CGFloat = 0
    /// CD 架收拢进度：手指按住横拖 = 1（全部竖起来挤成一排），松手展开回 0
    @State private var flowStack: CGFloat = 0
    /// 收拢 / 展开自己逐帧推（阻尼弹簧），不交给 SwiftUI 动画：两段动画首尾相接时 SwiftUI 会把终点先画一帧，整排闪一下
    @State private var flowStackDriver: Task<Void, Never>?
    @ObservedObject private var flowMode = FoldFlowMode.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct FoldNotice: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        let geo = LidGeometry(size: size, state: state, topInset: topInset, lyricW: lyricW, camera: camera,
                              foldH: foldH, flowLyric: flowStage, screenRadius: screenRadius)
        // 上沿直角铺满（屏幕自己的圆角会裁掉，内外屏都不会空出角来）；只有往下盖的下沿是圆角
        // 外屏铰链那侧屏幕是直角，玻璃那侧下角也直角，跟屏幕边一致
        let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: geo.bottomLeftR,
                                           bottomTrailingRadius: geo.bottomRightR, topTrailingRadius: 0,
                                           style: .circular)   // 正圆弧：要和摄像头开孔同心
            .path(in: geo.rect)
        // 封面流：只显示当前这一句（滚动模板会带出前后句，这里固定用逐字那套）
        let template = LyricTemplates.find(flowStage ? "karaoke" : templateID)
        let hideLyric = flowStage && flowMode.browsing
        // 封面流翻到背面看信息时，歌词让一让
        let flowBack = foldH != nil && foldCover == .flow && Int(flowTurns) % 2 == 1
        ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.animating)) { tl in
                let _ = tl.date
                let t = player.currentTime
                template.render(.make(lines: flowStage ? flowMode.hush.apply(player.lines, t: t) : player.lines,
                                      t: t, geo: geo, font: font))
            }
            // 浏览态：歌词掉进水里了（落字层在画），这里不再显示
            .opacity(hideLyric ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: hideLyric)
            // 没有衬底：字加一圈暗影，压在卵石上也看得清
            .shadow(color: .black.opacity(0.75), radius: 3, y: 1)
            .environment(\.lyricInk, inkOn ? CoverInk.ink(for: player.cover) : nil)
            if foldH != nil {
                // currentTime 不是 @Published，要跟着时间轴刷，不然后两句会停在旧的
                // 封面流：播放态信息条不显示，空出来的地方排后两句；浏览态歌词掉进水里了，后两句也藏
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.animating)) { tl in
                    let _ = tl.date
                    let t = player.currentTime
                    FoldNextLines(player: player, geo: geo, font: font, t: t,
                                  lines: flowStage ? flowMode.hush.apply(player.lines, t: t) : nil)
                }
                .opacity(hideLyric ? 0 : 1)
                .animation(.easeOut(duration: 0.2), value: hideLyric)
                if player.lines.isEmpty && !hideLyric {
                    Text("暂无歌词").font(.custom(font, size: 28)).foregroundStyle(.white.opacity(0.75))
                        .legibleHalo(Text("暂无歌词").font(.custom(font, size: 28)), size: 28)
                        .position(geo.focus)
                }
            }
            LidDetails(player: player, geo: geo)
                .frame(width: size.width, alignment: .topLeading)
                .opacity(Double(geo.openness))
        }
        .opacity(flowBack ? 0.12 : 1)
        .animation(.easeInOut(duration: 0.3), value: flowBack)
        .frame(width: size.width, height: geo.rect.maxY, alignment: .topLeading)
        .clipShape(shape)
        .background {
            if foldH != nil {
                FoldCoverPager(url: player.cover, size: geo.rect.size, style: foldCover, dx: foldSwipeX, side: foldSwipeSide,
                               flow: flowState(geo))
            }
        }
        .overlay {
            Capsule().fill(.white.opacity(0.5)).frame(width: 30, height: 4)
                .position(x: geo.rect.midX, y: geo.rect.maxY - 7)
                .opacity(foldH == nil ? Double(geo.openness) : 0)
        }
        .frame(width: size.width, height: geo.rect.maxY, alignment: .topLeading)
        .contentShape(shape)
        .overlay {
            if let notice = foldNotice {
                Text(notice.text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.82), in: Capsule())
                    // 展开态盖板只有一行高：提示挂在盖板下沿下面，不压住歌词
                    .offset(y: foldH == nil ? geo.rect.maxY / 2 + 24 : 0)
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, foldNotice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.2)) { foldNotice = nil }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: player.index) { _, _ in
            // 换歌了：翻面圈数归零（偶数圈 = 正面，画面不动；还在背面就直接回正面）
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { flowTurns = 0 }
            flowMode.songChanged()
        }
        .onChange(of: flowStage, initial: true) { _, on in
            flowMode.setStage(on)
            flowIntent = nil
            flowDropY = 0
            flowRecenter = 0
        }
        .onDisappear { flowMode.setStage(false) }
        .onChange(of: flowMode.phase) { old, new in
            // 停手 6 秒 / 点空白退回播放态：光标那张先留在中间，再弹回正在放的那首（不瞬移）
            guard old == .browsing, new == .playing, !player.queue.isEmpty else { return }
            if Int(flowTurns) % 2 == 1 { turnFlow() }
            let off = CGFloat(flowMode.cursor - player.index)
            guard off != 0, !reduceMotion else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { flowRecenter = off }
            withAnimation(FoldFlowMode.spring) { flowRecenter = 0 }
        }
        .onChange(of: foldH != nil) { _, folded in
            if !folded { foldNotice = nil }
            flowDragX = 0
            flowTurns = 0
            flowDropY = 0
            foldSwipeX = 0
            foldSwipeSide = 0
            foldSwipeAxis = nil
            foldSwipeBusy = false
        }
        .onChange(of: foldSwipeDragging) { _, dragging in
            guard !dragging else { return }
            // 拖动被系统取消（onEnded 不会来）时把卡片弹回；正常松手由 onEnded 处理，这里晚一拍再看
            DispatchQueue.main.async {
                foldSwipeAxis = nil
                guard !foldSwipeDragging, !foldSwipeBusy else { return }
                if flowDragX != 0 { snapBackFlowSwipe() }
                if flowDropY != 0 { snapBackFlowDrop() }
                flowIntent = nil
                if foldSwipeX != 0 { snapBackFoldSwipe() }
            }
        }
        .gesture(foldInteraction, isEnabled: foldH != nil)
        // 展开态（非半折叠）：不再下拉 / 点按拉开详情（详情已删掉），点一下只切字体背景
        .onTapGesture {
            guard foldH == nil else { return }
            foldLyricHalo.toggle()
            showFoldNotice(foldLyricHalo ? "字体背景 开" : "字体背景 关")
        }
        .onAppear { closeLidDetails() }
        .onChange(of: state.open) { _, _ in closeLidDetails() }
        .background(ScreenCornerReader(radius: $screenRadius).allowsHitTesting(false))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("歌词")
        .accessibilityHint(foldH == nil ? "点按切换字体背景"
                           : foldCover == .flow ? (flowMode.browsing
                               ? "左右滑挑歌，在中间那张上往下滑播放这首，点中间那张翻面，点空白处返回"
                               : "在封面上左右滑浏览专辑；在底部信息条上左右滑切换封面样式")
                           : "左右滑切换封面，点按切换字体背景")
    }

    static let foldSwipeSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)

    private var foldInteraction: some Gesture {
        // 先用与原盖板一致的 4pt 容差区分点按和拖动，再判方向和距离。
        DragGesture(minimumDistance: 4)
            .updating($foldSwipeDragging) { _, dragging, _ in dragging = true }
            .onChanged { v in
                guard foldH != nil, !reduceMotion, !foldSwipeBusy else { return }
                let dx = v.translation.width, dy = v.translation.height
                // 方向在走出 10pt 时锁定：横向才跟手，竖向这一把都不理
                if foldSwipeAxis == nil {
                    guard max(abs(dx), abs(dy)) >= 10 else { return }
                    foldSwipeAxis = abs(dx) > abs(dy)
                    // 封面流：在封面上拖 = 浏览 / 往下按着播放；在底下信息条上拖 = 照旧换样式
                    flowSwipeSongs = foldCover == .flow && v.startLocation.y < flowAreaBottom
                    if flowSwipeSongs {
                        let intent = flowIntentFor(v)
                        flowIntent = intent
                        if intent == .enterBrowse { flowMode.enterBrowse(player: player) }
                        if intent == .browse || intent == .enterBrowse, Int(flowTurns) % 2 == 1 { turnFlow() }
                    }
                }
                if flowSwipeSongs {
                    switch flowIntent {
                    case .enterBrowse?, .browse?:
                        // 收拢跟着手指走：按下不动 = 不收，手指划开 ~90pt 才完全竖成书脊（从当前状态接着收，不跳）
                        if flowStackBase == nil {
                            flowStackDriver?.cancel(); flowStackDriver = nil
                            flowStackBase = flowStack
                        }
                        let base = flowStackBase ?? 0
                        let p = min(1, abs(dx) / Self.flowStackRamp)
                        let eased = p * p * (3 - 2 * p)
                        flowStack = max(base * (1 - eased), base + (1 - base) * eased)
                        flowDragX = dx; flowMode.touch()
                    case .dropDrag?:
                        // 拉过「能掉下去」那条线时轻震一下：手里有数，松手就进水
                        let was = flowDropY >= FoldFlowModeRules.dropDistance
                        flowDropY = max(0, dy)
                        if !was && flowDropY >= FoldFlowModeRules.dropDistance { FoldFlowHaptics.shared.notch() }
                        flowMode.touch()
                    default: break
                    }
                    return
                }
                guard foldSwipeAxis == true else { return }
                if dx != 0 { foldSwipeSide = dx < 0 ? 1 : -1 }
                foldSwipeX = dx
            }
            .exclusively(before: SpatialTapGesture())
            .onEnded { result in
                guard foldH != nil else { return }
                switch result {
                case .first(let drag):
                    if flowSwipeSongs { endFlowSwipe(drag) } else { endFoldSwipe(drag) }
                case .second(let tap):
                    // 封面流：浏览态点中间那张 = 直接播放它，点空白处 = 回播放态
                    if foldCover == .flow, let f = foldH {
                        let onCenter = FoldFlowLayout.centerRect(FoldFlowLayout.geometry(width: size.width, foldH: f)).contains(tap.location)
                        switch FoldFlowModeRules.tap(phase: flowMode.phase, onCenter: onCenter) {
                        case .flip: turnFlow(); flowMode.touch(); return
                        case .play: playFlowCenter(); return
                        case .exitBrowse: flowMode.exitBrowse(); return
                        case .toggleHalo: break
                        }
                    }
                    foldLyricHalo.toggle()
                    showFoldNotice(foldLyricHalo ? "字体背景 开" : "字体背景 关")
                }
            }
    }

    /// 封面流占的那块（底下是「正在播放」信息条，那里左右滑换样式）
    private var flowAreaBottom: CGFloat { (foldH ?? 0) - LidGeometry.foldStripH }

    /// 半折叠上半屏正在显示封面流
    private var flowStage: Bool { foldH != nil && foldCover == .flow }

    /// 往下按多远 = 卡片完全掉下去（进度 1）
    private var flowDropTravel: CGFloat { max(120, (foldH ?? 400) * 0.45) }

    private func flowStateBase() -> FoldFlowState {
        var s = FoldFlowState(player: player, shift: 0, turns: 0, cursor: flowMode.browsing ? flowMode.cursor : nil)
        s.captionFont = CoverCaption.fontName(lyricFont: font)
        return s
    }

    private func flowIntentFor(_ v: DragGesture.Value) -> FoldFlowModeRules.DragIntent {
        let dx = v.translation.width, dy = v.translation.height
        let onCenter = foldH.map {
            FoldFlowLayout.centerRect(FoldFlowLayout.geometry(width: size.width, foldH: $0)).insetBy(dx: -12, dy: -12)
                .contains(v.startLocation)
        } ?? false
        return FoldFlowModeRules.intent(phase: flowMode.phase, horizontal: abs(dx) > abs(dy), down: dy > 0,
                                        inFlow: true, onCenter: onCenter)
    }

    private func flowState(_ geo: LidGeometry) -> FoldFlowState? {
        guard let f = foldH else { return nil }
        let g = FoldFlowLayout.geometry(width: size.width, foldH: f)
        var s = flowStateBase()
        s.turns = flowTurns
        // 收拢态（拖动中）一个书脊宽挪一张、不限张数；平时还是原来的跟手规则
        s.shift = flowShift(dx: flowDragX, g: g, base: s) + flowRecenter
        s.stack = flowStack
        s.spread = flowMode.browsing ? 0 : 1
        s.drop = min(1, flowDropY / flowDropTravel)
        return s
    }

    /// 中间那张翻一面：上游翻面的时长，缓动在 CoverFlowRules.flip 里按上游曲线套
    private func turnFlow() {
        if reduceMotion {
            flowTurns += 1
            return
        }
        withAnimation(.linear(duration: FoldFlowLayout.flipDuration)) { flowTurns += 1 }
    }

    /// 封面流松手：横着拖 = 挪浏览光标（过 1/3 张或甩得够快就挪一张，不切歌）；
    /// 在中间那张上往下拖够远 / 甩得够快 = 专辑掉进水里，播放这首，回播放态
    private func endFlowSwipe(_ drag: DragGesture.Value) {
        let dx = drag.translation.width, dy = drag.translation.height
        let intent = flowIntent ?? flowIntentFor(drag)
        flowIntent = nil
        foldSwipeAxis = nil
        guard !foldSwipeBusy, let f = foldH else { return }
        switch intent {
        case .none:
            if flowDragX != 0 { snapBackFlowSwipe() }
            if flowDropY != 0 { snapBackFlowDrop() }
            return
        case .dropDrag:
            endFlowDrop(dx: dx, dy: dy, predictedDy: drag.predictedEndTranslation.height)
            return
        case .enterBrowse, .browse:
            break
        }
        if intent == .enterBrowse, !flowMode.browsing { flowMode.enterBrowse(player: player) }
        let base = flowStateBase()
        if reduceMotion {
            // 减少动态效果：不跟手，过了 40pt 直接挪光标
            flowDragX = 0
            flowStackDriver?.cancel(); flowStackDriver = nil
            flowStack = 0
            guard abs(dx) > 40 else { return }
            if dx < 0, base.hasNext { flowMode.move(by: 1, count: base.covers.count) }
            else if dx > 0, base.hasPrev { flowMode.move(by: -1, count: base.covers.count) }
            return
        }
        // 松手：不再先收拢滑到位再转正——就地从当前姿态直接展开，同时顺势滑到最近那张（快甩会多走几张）
        let g = FoldFlowLayout.geometry(width: size.width, foldH: f)
        let now = flowShift(dx: dx, g: g, base: base)
        let aim = now
        let step = Int(min(CGFloat(base.covers.count - 1 - base.center), max(CGFloat(-base.center), aim.rounded())))
        // 光标直接换到落点，剩下的差额记在 flowRecenter 里：这一帧画面一动不动
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if step != 0 { flowMode.move(by: step, count: base.covers.count) }
            flowRecenter = now - CGFloat(step)
            flowDragX = 0
        }
        // 位置和收拢一起用同一根弹簧归零：边滑边展开，一个动作完成
        driveFlowStack(to: 0, recenter: true)
    }

    /// 点中间那张：回播放态并播它（就是那首正在放的就只续播）
    private func playFlowCenter() {
        let target = FoldFlowModeRules.playTarget(cursor: flowMode.cursor, playing: player.index, count: player.queue.count)
        // 半折叠：照旧带动画退浏览（两侧让开、中间沉下去那一下要留着）
        guard FoldFlowLayout.stage else {
            flowMode.exitBrowse()
            if let target { player.jump(to: target) } else if !player.isPlaying { player.play() }
            return
        }
        // 听歌模式：先换歌再退浏览、同一帧不带动画：否则退浏览那一下排子先滚回旧歌、换歌又滚回来，看着闪一下
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if let target { player.jump(to: target) } else if !player.isPlaying { player.play() }
            flowMode.exitBrowse(animated: false)
        }
    }

    /// 往下按中间那张松手：够了就掉进水里起播，不够弹回
    private func endFlowDrop(dx: CGFloat, dy: CGFloat, predictedDy: CGFloat) {
        guard flowMode.browsing, FoldFlowModeRules.dropsToPlay(dx: dx, dy: dy, predictedDy: predictedDy) else {
            if flowDropY != 0 { snapBackFlowDrop() }
            return
        }
        let target = FoldFlowModeRules.playTarget(cursor: flowMode.cursor, playing: player.index, count: player.queue.count)
        let finish = {
            var t = Transaction()
            t.disablesAnimations = true
            // 先回播放态（静音区封口），再跳歌：换歌时静音区直接作废
            withTransaction(t) {
                flowMode.exitBrowse(animated: false)
                if let target { player.jump(to: target) } else if !player.isPlaying { player.play() }
                flowDropY = 0
            }
            foldSwipeBusy = false
        }
        if reduceMotion {
            finish()
            return
        }
        foldSwipeBusy = true
        // 松手后接着往下掉：甩得快掉得快（按剩下的距离和手速算时长），加速落水，落水那一下溅水 + 震
        let left = max(1, flowDropTravel - flowDropY)
        let v = max(0, predictedDy - dy) * 4
        let dur = min(0.34, max(0.14, Double(left / max(400, v))))
        withAnimation(.timingCurve(0.5, 0, 0.9, 0.6, duration: dur), completionCriteria: .removed) {
            flowDropY = flowDropTravel
        } completion: {
            CoverSink.shared.splash()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 1.0)
            finish()
        }
    }

    private func snapBackFlowDrop() {
        withAnimation(Self.foldSwipeSpring) { flowDropY = 0 }
    }

    @State private var flowStackTarget: CGFloat = 0
    /// 手指先划这么远把整排竖起来，竖好了才开始挪——没收拢完的盒子不过中间（半收拢时过中间会翻一大截，看着像跳）
    static let flowStackRamp: CGFloat = 56

    /// 拖动位移 → 挪了几张：扣掉竖起来那段，剩下的一个书脊宽一张
    private func flowShift(dx: CGFloat, g: CDShelfGeometry, base: FoldFlowState) -> CGFloat {
        let dead = Self.flowStackRamp * (1 - (flowStackBase ?? (dx == 0 ? 1 : 0)))
        let eff = dx < 0 ? min(0, dx + dead) : max(0, dx - dead)
        return CoverFlowRules.stackShift(dx: eff, pitch: g.stackPitch, center: base.center, count: base.covers.count)
    }

    /// 这次拖动开始时的收拢进度（拖动中从它接着收）
    @State private var flowStackBase: CGFloat?

    /// 收拢进度逐帧推到 target：阻尼弹簧（有质量、有一点点过冲再回来），每帧只改值不带动画
    private func driveFlowStack(to target: CGFloat, response: Double = 0.55, damping: Double = 1.0, recenter: Bool = false) {
        flowStackDriver?.cancel()
        flowStackBase = nil
        flowStackTarget = target
        let omega = 2 * Double.pi / response
        flowStackDriver = Task { @MainActor in
            var x = Double(flowStack), v = 0.0
            var r = Double(flowRecenter), rv = 0.0
            var last = CACurrentMediaTime()
            var t = Transaction()
            t.disablesAnimations = true
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                let now = CACurrentMediaTime()
                var dt = min(0.034, now - last)
                last = now
                // 半步积分，60/120Hz 都稳
                while dt > 0 {
                    let h = min(dt, 1.0 / 240)
                    let a = -omega * omega * (x - Double(target)) - 2 * damping * omega * v
                    v += a * h
                    x += v * h
                    if recenter {
                        let ra = -omega * omega * r - 2 * damping * omega * rv
                        rv += ra * h
                        r += rv * h
                    }
                    dt -= h
                }
                let done = abs(x - Double(target)) < 0.002 && abs(v) < 0.01
                    && (!recenter || (abs(r) < 0.002 && abs(rv) < 0.01))
                withTransaction(t) {
                    flowStack = done ? target : CGFloat(min(1.04, max(-0.04, x)))
                    if recenter { flowRecenter = done ? 0 : CGFloat(r) }
                }
                if done { break }
            }
            if !Task.isCancelled { flowStackDriver = nil }
        }
    }

    private func snapBackFlowSwipe() {
        foldSwipeBusy = true
        withAnimation(Self.foldSwipeSpring, completionCriteria: .removed) {
            flowDragX = 0
        } completion: {
            foldSwipeBusy = false
        }
        if flowStack != 0 { driveFlowStack(to: 0) }
    }

    /// 封面样式循环里的相邻一张：step = +1 下一张（左滑），-1 上一张（右滑）
    private func foldCoverNeighbor(_ step: Int) -> FoldCoverStyle {
        let styles = FoldCoverStyle.allCases
        let index = styles.firstIndex(of: foldCover) ?? 0
        return styles[(index + step + styles.count) % styles.count]
    }

    private func endFoldSwipe(_ drag: DragGesture.Value) {
        let dx = drag.translation.width, dy = drag.translation.height
        let horizontal = foldSwipeAxis ?? (abs(dx) > abs(dy))
        foldSwipeAxis = nil
        guard !foldSwipeBusy else { return }
        if reduceMotion {
            // 减少动态效果：不跟手、不位移，过了 40pt 就交叉淡入到下一张
            guard horizontal, abs(dx) > 40 else { return }
            let target = foldCoverNeighbor(dx < 0 ? 1 : -1)
            withAnimation(.easeInOut(duration: 0.35)) { foldCover = target }
            showFoldNotice(target.name)
            return
        }
        guard horizontal, dx != 0 else {
            if foldSwipeX != 0 { snapBackFoldSwipe() }
            return
        }
        let w = size.width, travel = w + FoldCoverPager.gap
        let predicted = drag.predictedEndTranslation.width
        // 拖过 1/3 宽，或者甩得够快（预测落点过半宽且同方向）就翻页，否则弹回
        let flung = abs(predicted) > w / 2 && predicted.sign == dx.sign && abs(dx) > 12
        guard abs(dx) > w / 3 || flung else {
            snapBackFoldSwipe()
            return
        }
        let target = foldCoverNeighbor(dx < 0 ? 1 : -1)
        foldSwipeSide = dx < 0 ? 1 : -1
        foldSwipeBusy = true
        withAnimation(Self.foldSwipeSpring, completionCriteria: .removed) {
            foldSwipeX = dx < 0 ? -travel : travel
        } completion: {
            // 新卡已经停在原位：换成「当前样式」并把位移清零，画面不动（卡片按样式认身份，不会重绘闪一下）
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                foldCover = target
                foldSwipeX = 0
                foldSwipeSide = 0
            }
            foldSwipeBusy = false
            showFoldNotice(target == .flow ? "封面流 · 左右滑浏览，往下滑播放" : target.name)
        }
    }

    /// 没翻过去：两张卡一起弹回原位，相邻卡跟着退出屏幕，动画结束才把它拿掉
    private func snapBackFoldSwipe() {
        foldSwipeBusy = true
        withAnimation(Self.foldSwipeSpring, completionCriteria: .removed) {
            foldSwipeX = 0
        } completion: {
            foldSwipeSide = 0
            foldSwipeBusy = false
        }
    }

    /// 详情已删除：盖板永远收着（调试环境变量 / 旧状态拉开过也收回去）
    private func closeLidDetails() {
        guard state.open || state.drag != 0 else { return }
        state.open = false
        state.drag = 0
    }

    private func showFoldNotice(_ text: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.15)) { foldNotice = FoldNotice(text: text) }
    }
}

/// 封面主色的一段字（歌名用），字底下带局部虚化
struct InkText: View {
    let text: String
    let font: Font
    var size: CGFloat = 26
    let ink: CoverInkImage?
    var body: some View {
        let base = Text(text).font(font)
        base.foregroundStyle(ink.map { Color($0.main) } ?? .white).lineLimit(2)
            .legibleHalo(base, size: size)
    }
}

/// 收起时的小封面
struct LidCover: View {
    let url: URL?
    var body: some View {
        Group {
            if let url, let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else { Color.white.opacity(0.12) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
    }
}

/// 拉开后的详情：左大封面，右歌名 / 歌手 / 专辑（原半折上半屏那套）。
struct LidDetails: View {
    @ObservedObject var player: SongPlayer
    @AppStorage("lyricInk") private var inkOn = true
    /// 水底封面常驻（设置 › 外观）：封面只在池底一份，盖板详情区不再画封面，歌名歌手靠左
    @AppStorage(CoverSink.storageKey) private var underwater = true
    let geo: LidGeometry
    @ObservedObject private var flowMode = FoldFlowMode.shared
    var body: some View {
        if let f = geo.foldH {
            // 封面流播放态：歌名已经沉在下半屏水底，上半屏不再放信息条（歌词用这块地方）；浏览态照旧
            foldStrip(f)
                .opacity(geo.flowLyric ? 0 : 1)
                .animation(.easeOut(duration: 0.25), value: flowMode.browsing)
        } else { lidBody }
    }

    /// 半折叠：歌词是主角；封面缩成小方块，和歌名/歌手/专辑排成一条，贴在折痕上方
    private func foldStrip(_ f: CGFloat) -> some View {
        let ink = inkOn ? CoverInk.ink(for: player.cover) : nil
        let side: CGFloat = 64
        _ = side
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.title).font(.custom(AppFonts.round, size: 20)).lineLimit(1)
                    .foregroundStyle(ink.map { Color($0.main) } ?? .white)
                HStack(spacing: 6) {
                    Text(player.artist)
                    if let a = player.info?.albumName, !a.isEmpty {
                        Text("·")
                        Text(a)
                    }
                }
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
            }
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(height: LidGeometry.foldStripH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .offset(y: f - LidGeometry.foldStripH)
    }

    private var lidBody: some View {
        let side = geo.detailH
        return HStack(alignment: .center, spacing: 18) {
            if !underwater {
                Group {
                    if let u = player.cover, let img = UIImage(contentsOfFile: u.path) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else { Color.white.opacity(0.1) }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: LidGeometry.detailCoverRadius, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                InkText(text: player.title, font: .custom(AppFonts.round, size: 26), ink: inkOn ? CoverInk.ink(for: player.cover) : nil)
                Text(player.artist).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    .legibleHalo(Text(player.artist).font(.system(size: 15)), size: 15)
                if let a = player.info?.albumName, !a.isEmpty {
                    Text("《\(a)》").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        .legibleHalo(Text("《\(a)》").font(.system(size: 13)), size: 13)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            Spacer(minLength: 0)
        }
        // 行高固定 = 封面边长：封面永远贴在 detailTop（水底封面按 detailCoverRect 对位），文字在这一行里居中
        .frame(height: side)
        .padding(.horizontal, LidGeometry.detailPadX)
        .padding(.top, geo.detailTop)
        // 跟着玻璃从歌词下面滑出来
        .offset(y: -(1 - geo.openness) * 40)
    }
}

// MARK: - 落字：唱完一句，字从玻璃下沿掉进鱼池

@MainActor
final class LidDropper {
    struct Item {
        let ch: String
        let size: CGFloat
        let pos: CGPoint
        let scale: CGFloat
        let rot: Double
        let alpha: Double
        /// 起飞时的横坐标（取封面颜色用）
        var home: CGFloat = 0
    }

    private struct Drop {
        let key: Int
        let ch: String
        let size: CGFloat
        let home: CGPoint
        let land: CGPoint
        let landScale: CGFloat
        let rot: Double
        let order: Int
        let count: Int
    }

    static let fallDur = 1.0
    static func stagger(_ n: Int) -> Double { min(0.06, 0.45 / Double(max(n, 1))) }

    private var cache: [Int: [Drop]] = [:]
    private var cacheGeo: LidGeometry?
    private var landed = Set<Int>()
    private var lastT: Double = -10
    /// 上一帧有字在空中
    private(set) var busy = false

    func frame(t: Double, lines: [LyricLine], geo: LidGeometry, pond: CGRect, font: String,
               controller: PondController) -> [Item] {
        let out = frameItems(t: t, lines: lines, geo: geo, pond: pond, font: font, controller: controller)
        busy = !out.isEmpty
        return out
    }

    private func frameItems(t: Double, lines: [LyricLine], geo: LidGeometry, pond: CGRect, font: String,
                            controller: PondController) -> [Item] {
        if cacheGeo != geo { cache.removeAll(); cacheGeo = geo }
        // 拖进度 / 换歌：已经过去的句子算落过了，不补放
        if abs(t - lastT) > 1.0 {
            landed.removeAll()
            for l in lines where l.end + Self.fallDur + Double(l.text.count) * Self.stagger(l.text.count) < t {
                for i in 0..<l.text.count { landed.insert(l.id * 1000 + i) }
            }
        }
        lastT = t
        var out: [Item] = []
        for l in lines where t >= l.end && t < l.end + Self.fallDur + Double(l.text.count) * Self.stagger(l.text.count) + 0.1 {
            let drops = cache[l.id] ?? layout(l, geo, pond, font)
            cache[l.id] = drops
            for d in drops where !landed.contains(d.key) {
                let f = (t - l.end - Double(d.order) * Self.stagger(d.count)) / Self.fallDur
                if f <= 0 {
                    out.append(Item(ch: d.ch, size: d.size, pos: d.home, scale: 1, rot: 0, alpha: 1, home: d.home.x))
                    continue
                }
                if f >= 1 {
                    landed.insert(d.key)
                    controller.land(d.ch, at: CGPoint(x: d.land.x - pond.minX, y: d.land.y - pond.minY),
                                    fontSize: Float(d.size * d.landScale), font: font, rotation: Float(d.rot))
                    continue
                }
                // 先轻轻一沉，再重力加速往下掉，越掉越小（离镜头越来越远）
                let fy = f * f
                let fx = f * f * (3 - 2 * f)
                let pos = CGPoint(x: d.home.x + (d.land.x - d.home.x) * fx, y: d.home.y + (d.land.y - d.home.y) * fy)
                let s = 1 + (d.landScale - 1) * CGFloat(fx)
                out.append(Item(ch: d.ch, size: d.size, pos: pos, scale: s, rot: d.rot * f, alpha: 1 - 0.25 * f, home: d.home.x))
            }
        }
        return out
    }

    private func layout(_ l: LyricLine, _ geo: LidGeometry, _ pond: CGRect, _ font: String) -> [Drop] {
        let size = geo.fontSize(l.text, font: font)
        let ws = LyricMetrics.widths(l.text, font: font, size: size)
        let total = ws.reduce(0, +)
        var x = geo.focus.x - total / 2
        var out: [Drop] = []
        let chars = Array(l.text).map(String.init)
        let visible = chars.filter { $0 != " " }.count
        var order = 0
        for (i, c) in chars.enumerated() {
            defer { x += ws[i] }
            if c == " " { continue }
            let home = CGPoint(x: x + ws[i] / 2, y: geo.focus.y)
            var land = CGPoint(x: home.x + (CGFloat(hash01(l.id, i, 1)) - 0.5) * 40,
                               y: geo.rect.maxY + 50 + CGFloat(hash01(l.id, i, 2)) * pond.height * 0.28)
            land.x = min(max(land.x, pond.minX + 24), pond.maxX - 24)
            land.y = min(max(land.y, pond.minY + 24), pond.maxY - 120)
            out.append(Drop(key: l.id * 1000 + i, ch: c, size: size, home: home, land: land,
                            landScale: min(0.8, 30 / size), rot: (hash01(l.id, i, 3) - 0.5) * 1.2,
                            order: order, count: visible))
            order += 1
        }
        return out
    }
}

/// 稳定的伪随机 0…1（同一句同一字每次一样）
private func hash01(_ a: Int, _ b: Int, _ c: Int) -> Double {
    var x = UInt64(truncatingIfNeeded: a &* 73856093 ^ b &* 19349663 ^ c &* 83492791) &+ 0x9E3779B97F4A7C15
    x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
    x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
    x ^= x >> 31
    return Double(x % 10_000) / 10_000
}

/// 落字画布：整屏、不接收触摸。字从玻璃下沿掉进鱼池，落水那一刻交给鱼池（溅水花 → 下沉 → 鱼来吃）。
struct LidDropCanvas: View {
    let dropper: LidDropper
    @ObservedObject var player: SongPlayer
    let controller: PondController
    let geo: LidGeometry
    let pond: CGRect
    let font: String
    @AppStorage("lyricInk") private var inkOn = true

    var body: some View {
        // 有字在往下掉才 60 帧，平时 30 帧（这层只是算落字时机，空着也每帧触发整套界面刷新）
        TimelineView(.animation(minimumInterval: dropper.busy ? 1.0 / 60 : 1.0 / 30, paused: !player.animating)) { tl in
            let _ = tl.date
            let ink = inkOn ? CoverInk.ink(for: player.cover) : nil
            Canvas { ctx, _ in
                _ = tl.date
                controller.energy = player.energy()
                // 封面流：浏览时当前那句提前落水、之后唱到的句子不落（静音区）
                let t = player.currentTime
                let items = dropper.frame(t: t, lines: geo.flowLyric ? FoldFlowMode.shared.hush.apply(player.lines, t: t) : player.lines,
                                          geo: geo, pond: pond, font: font, controller: controller)
                guard !items.isEmpty else { return }
                func place(_ c: inout GraphicsContext, _ it: LidDropper.Item, dy: CGFloat = 0) {
                    c.translateBy(x: it.pos.x, y: it.pos.y + dy)
                    c.rotate(by: .radians(it.rot))
                    c.scaleBy(x: it.scale, y: it.scale)
                }
                // 贴身暗晕：落到卵石上也看得清
                ctx.drawLayer { l in
                    l.addFilter(.blur(radius: 4))
                    for it in items {
                        var c = l
                        c.opacity = it.alpha * 0.7
                        place(&c, it)
                        c.draw(ctx.resolve(Text(it.ch).font(.custom(font, size: it.size)).foregroundColor(.black)), at: .zero)
                    }
                }
                ctx.drawLayer { l in
                    l.addFilter(.shadow(color: (ink.map { Color($0.main) } ?? Color(red: 1, green: 0.86, blue: 0.6)).opacity(0.7), radius: 8))
                    for it in items {
                        var c = l
                        c.opacity = it.alpha
                        place(&c, it)
                        let col = ink.map { Color($0.main) } ?? .white
                        c.draw(ctx.resolve(Text(it.ch).font(.custom(font, size: it.size)).foregroundColor(col)), at: .zero)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 一首歌最长一句的宽度（按歌词内容缓存，换歌才重算）。
@MainActor
final class LidWidthCache {
    private var key = ""
    private var value: CGFloat = 220
    func width(_ lines: [LyricLine], font: String) -> CGFloat {
        let k = font + "|" + String(lines.count) + "|" + (lines.first?.text ?? "") + (lines.last?.text ?? "")
        if k != key {
            key = k
            let w = lines.map { LyricMetrics.widths($0.text, font: font, size: LidGeometry.maxFont).reduce(0, +) }.max() ?? 0
            value = max(180, ceil(w))
        }
        return value
    }
}

/// 半折叠：当前句下面淡淡排出后两句，上半屏不空
struct FoldNextLines: View {
    @ObservedObject var player: SongPlayer
    let geo: LidGeometry
    let font: String
    /// 显式传进来：子视图输入不变时 SwiftUI 不重算 body
    let t: Double
    /// 封面流：落水静音区处理过的句子（和大字同一份），nil = 原样
    var lines: [LyricLine]? = nil
    var body: some View {
        let lines = self.lines ?? player.lines
        // 舞台句（大字）之后的两句；上一句落水时整列跟着往上顶一格
        let stage = lines.firstIndex { t < $0.end } ?? lines.count
        // 和大字同一个节奏：上一句落水（第一句 = 开唱前 0.85 秒）时一起往上顶
        var e = 1.0
        if stage < lines.count {
            let from = stage > 0 ? lines[stage - 1].end : lines[stage].start - 0.85
            let x = min(max((t - from) / 0.55, 0), 1)
            e = 1 - pow(1 - x, 3)
        }
        let gap: CGFloat = 46
        return ZStack {
            ForEach(Array(min(lines.count, stage + 1)..<min(lines.count, stage + 4)), id: \.self) { k in
                let slot = CGFloat(k - stage - 1)            // 0 = 大字下面第一行
                let y = geo.focus.y + 62 + gap * (slot + 1 - CGFloat(e))
                let op = slot == 0 ? 0.5 - 0.2 * (1 - e) : slot == 1 ? 0.3 + 0.2 * (1 - e) : 0.3 * (1 - e)
                FoldNextLine(text: lines[k].text, font: font,
                             size: geo.fontSize(lines[k].text, font: font) * 0.55, opacity: op)
                    .frame(width: geo.nextLineWidth)
                    .position(x: geo.focus.x, y: y)
            }
        }
        .frame(width: geo.size.width, height: geo.rect.maxY)
    }
}

private struct FoldNextLine: View {
    let text: String
    let font: String
    let size: CGFloat
    let opacity: Double
    var body: some View {
        let t = Text(text).font(.custom(font, size: size))
        t.lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(Color.white.opacity(opacity))
            .legibleHalo(t, size: size)
    }
}

/// 半折叠：整张封面自动裁剪铺满上半屏；上下压一层渐暗，歌词和底部信息条压在上面读得清
/// 半折叠上半屏的封面铺法
enum FoldCoverStyle: String, CaseIterable, Identifiable {
    case whole, fill, flow, blur
    var id: String { rawValue }
    var name: String {
        switch self {
        case .whole: "完整封面"
        case .fill: "铺满裁剪"
        case .flow: "封面流"
        case .blur: "完全虚化"
        }
    }
    /// 上半屏看得见封面的样式：在下半屏水面投倒影
    var castsReflection: Bool { self != .blur }
}

/// 半折叠上半屏的上下渐暗：歌词和底部信息条压在上面读得清
struct FoldCoverScrim: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .black.opacity(0.30), location: 0),
                               .init(color: .black.opacity(0.05), location: 0.35),
                               .init(color: .black.opacity(0.10), location: 0.6),
                               .init(color: .black.opacity(0.60), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }
}

/// 半折叠封面解码缓存：同一张封面只解一次，左右滑时两张卡并排、每帧重算 body 都不再读盘解码
enum FoldCoverImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 6
        return c
    }()

    static func image(_ url: URL) -> UIImage? {
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let raw = UIImage(contentsOfFile: url.path) else { return nil }
        let img = raw.preparingForDisplay() ?? raw
        cache.setObject(img, forKey: key)
        return img
    }
}

/// 半折叠上半屏左右滑换封面方式：卡片分页。
/// 当前样式一张卡跟着手指走，相邻样式（循环）的卡从屏幕边缘跟进；卡与卡之间留一道缝、带圆角，
/// 跟进的那张先缩小变暗，滑到位时恢复。静止时只画一张、满宽直角，和原来一样。
/// 卡片按样式认身份：翻页完成后外面把 style 换成新样式、dx 清零，新卡原地不动，不会重绘闪一下。
struct FoldCoverPager: View {
    let url: URL?
    let size: CGSize
    let style: FoldCoverStyle
    /// 跟手位移：< 0 往左拖（露出下一张），> 0 往右拖（露出上一张）
    let dx: CGFloat
    /// 相邻卡在哪边（+1 右 / -1 左 / 0 无）。和 dx 分开存：弹回动画里 dx 回到 0 之前相邻卡不能先被拿掉
    var side: Int = 0
    /// 封面流那张卡要画的东西（队列封面、拖动位移、翻面）
    var flow: FoldFlowState? = nil
    /// 卡与卡之间的缝
    static let gap: CGFloat = 14
    /// 移动中的卡片圆角：与面板玻璃卡同一档（22pt continuous）
    static let cornerRadius: CGFloat = 22

    private struct Card: Identifiable {
        let style: FoldCoverStyle
        let x: CGFloat
        /// 0 = 完全在位，1 = 刚从边缘露头
        let away: CGFloat
        var id: FoldCoverStyle { style }
    }

    private var cards: [Card] {
        let travel = size.width + Self.gap
        guard side != 0, travel > 0 else { return [Card(style: style, x: 0, away: 0)] }
        let styles = FoldCoverStyle.allCases
        let index = styles.firstIndex(of: style) ?? 0
        let step = side > 0 ? 1 : -1
        let neighbor = styles[(index + step + styles.count) % styles.count]
        let p = min(1, abs(dx) / travel)
        let current = Card(style: style, x: dx, away: p)
        guard neighbor != style else { return [current] }
        // 左拖（step=+1）下一张在右边：x = dx + 宽；右拖上一张在左边：x = dx - 宽
        return [current, Card(style: neighbor, x: dx + CGFloat(step) * travel, away: 1 - p)]
    }

    var body: some View {
        // 圆角只在离开原位时出现，任一张卡贴回原位就收成满宽直角（盖板上沿直角的规矩不破，翻页落定也不跳角）
        let travel = size.width + Self.gap
        let fromRest = min(abs(dx), max(0, travel - abs(dx)))
        let radius = Self.cornerRadius * min(1, fromRest / 40)
        ZStack {
            Color.black
            ForEach(cards) { card in
                Group {
                    if card.style == .flow, let flow {
                        FoldCoverFlow(state: flow, size: size, foldH: size.height)
                    } else {
                        FoldCoverFill(url: url, size: size, style: card.style, scrim: false)
                    }
                }
                    .overlay(Color.black.opacity(0.45 * card.away))
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .scaleEffect(1 - 0.08 * card.away)
                    .offset(x: card.x)
            }
            FoldCoverScrim()
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

struct FoldCoverFill: View {
    let url: URL?
    let size: CGSize
    let style: FoldCoverStyle
    /// 上下渐暗压层；卡片分页时由外层统一压一层固定的，卡片自己不带
    var scrim = true
    var body: some View {
        ZStack {
            if let u = url, let img = FoldCoverImageCache.image(u) {
                foldArtwork(img)
                    .compositingGroup()
                    .id(style)
                    .transition(.opacity)
            } else {
                Color(white: 0.12)
            }
            if scrim {
                FoldCoverScrim().zIndex(1)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .animation(.easeInOut(duration: 0.5), value: url)
        .animation(.easeInOut(duration: 0.35), value: style)
    }

    private func foldArtwork(_ img: UIImage) -> some View {
        ZStack {
            switch style {
            case .fill:
                // 整张封面裁剪铺满
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            case .blur, .flow:
                // 只要封面的颜色，看不出图（封面流的底色也是它；卡片分页里封面流那张用它当过渡）
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 60, opaque: true)
                    .clipped()
                Color.black.opacity(0.22)
            case .whole:
                // 底层：同一张封面放大铺满 + 重虚化 = 边缘延展
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 40, opaque: true)
                    .clipped()
                Color.black.opacity(0.18)
                // 上层：完整封面不裁，四边羽化融进延展的底色
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .mask {
                        let side = min(size.width, size.height)
                        RoundedRectangle(cornerRadius: side * 0.06)
                            .frame(width: side - 36, height: side - 36)
                            .blur(radius: 18)
                    }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
