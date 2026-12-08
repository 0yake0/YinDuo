import PondKit
import SwiftUI

/// 水底封面（常驻）：有当前歌时，专辑封面一直躺在池底，旁边沉一行立体字歌名 + 歌手。
/// 封面和字都由鱼池（Metal 池底层）画：被水折射、焦散流过、鱼从上面游过；字的扭动和焦散只有封面的一半。
/// 换歌：旧的一起浮走、新的一起沉下（0.8s + 落底涟漪）。半折叠时上半屏已有封面 → 水底这份浮走。
/// 点水底封面不弹专辑卡（只是点水）；点底栏黑胶仍是原来的弹专辑卡。
@MainActor
final class CoverSink: ObservableObject {
    static let shared = CoverSink()
    /// 设置键：true = 水底封面常驻（默认），false = 池底没有封面（旧版）
    static let storageKey = "coverUnderwater"
    /// 设置键：水面反光系数（天空倒影 / 菲涅尔 / 太阳高光一起乘），1 = 主题原样
    static let glareKey = "pondSurfaceGlare"
    static let defaultGlare = 0.45
    static let rippleKey = "pondCoverRipple"
    static let defaultRipple = 0.3
    /// 设置键：水底封面水平位置（left = 和盖板内容左边距对齐，center = 居中）
    static let alignKey = "coverResidentAlign"
    static var enabled: Bool { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }

    /// 点了水底封面：底栏打开原来的专辑卡（计数变一次开一次）
    @Published var albumRequest = 0
    /// 当前落点（池子坐标），点水命中判断用
    @Published private(set) var rect: CGRect = .zero
    private weak var controller: PondController?

    /// 展开（非半折叠）时点了水底封面：把 CD 架从水里捞上来选歌（计数变一次捞一次）
    @Published var pickRequest = 0
    /// 现在是不是半折叠（半折叠上半屏本来就有 CD 架，点水底不捞）
    var folded = false

    /// 接到鱼池。点水底封面不弹专辑卡；展开状态下点中它 = 捞出 CD 架选专辑，点别处只出涟漪
    func attach(_ controller: PondController) {
        self.controller = controller
        controller.onTap = { [weak self] p in
            guard let self, !self.folded, self.rect.insetBy(dx: -10, dy: -10).contains(p) else { return }
            self.pickRequest += 1
        }
    }

    /// 进后台期间最后一次要的状态（回前台再交给鱼池）
    private var deferred: (Target, PondController)?

    func apply(_ t: Target, to controller: PondController) {
        // 后台：系统按切换器快照的尺寸重排（宽度 / 封面边长都会变），这些过渡排版不往鱼池推，
        // 只记最后一次；回前台 resume() 再交一次（那时排版已经回到前台尺寸）
        if controller.suspended {
            deferred = (t, controller)
            return
        }
        deferred = nil
        push(t, to: controller)
    }

    /// 回前台：把后台期间攒下的最后一次状态交给鱼池
    func resume() {
        guard let (t, c) = deferred, !c.suspended else { return }
        deferred = nil
        push(t, to: c)
    }

    private func push(_ t: Target, to controller: PondController) {
        rect = t.rect
        controller.setCover(t.url, rect: t.rect, cornerRadius: Self.radius(t.rect.width), shown: t.shown,
                            caption: t.caption?.image, captionKey: t.caption?.key ?? "",
                            captionRect: t.captionRect, captionShown: t.captionShown)
    }

    /// 远程封面落到本地临时文件（和取歌时同一个文件名 = 起播后水底不重沉一次）
    static func localCover(_ url: URL) async -> URL? {
        if url.isFileURL { return url }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(abs(url.absoluteString.hashValue)).jpg")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        try? data.write(to: dest)
        return dest
    }

    /// 封面掉进水里：落点溅一圈水
    func splash() {
        guard let c = controller, rect.width > 0 else { return }
        c.splash(at: CGPoint(x: rect.midX, y: rect.midY), strength: 1.4)
    }

    /// 圆角跟着边长走（盖板那张 170pt 配 14pt）
    static func radius(_ side: CGFloat) -> CGFloat { max(10, side * 14 / 170) }

    /// 这一帧鱼池要的封面状态
    struct Target: Equatable {
        var url: URL?
        /// 池子视图坐标
        var rect: CGRect
        var shown: Bool
        var caption: CoverCaption.Rendered?
        var captionRect: CGRect
        var captionShown: Bool
    }

    // MARK: 歌名字图缓存（同一首同一字体只画一次）

    private var captionCache: [String: CoverCaption.Rendered] = [:]
    func caption(title: String, artist: String, font: String, width: CGFloat, align: CoverResidentLayout.Align) -> CoverCaption.Rendered? {
        guard !title.isEmpty else { return nil }
        let key = [title, artist, font, String(Int(width)), align.rawValue].joined(separator: "|")
        if let c = captionCache[key] { return c }
        guard let c = CoverCaption.render(title: title, artist: artist, font: font, width: width, align: align, key: key)
        else { return nil }
        if captionCache.count > 16 { captionCache.removeAll() }   // 水底一份 + 封面流浏览态几张
        captionCache[key] = c
        return c
    }
}

/// 水底歌名：立体字（暖象牙字面 + 右下深色侧面 + 一圈薄暗描边），画成预乘 alpha 的 CGImage 交给鱼池。
enum CoverCaption {
    struct Rendered: Equatable {
        let image: CGImage
        let key: String
        /// 点
        let size: CGSize
        static func == (a: Rendered, b: Rendered) -> Bool { a.key == b.key }
    }

    /// 字面：暖象牙白（不用纯白，免得和焦散高光混在一起）
    static let face = Color(red: 1.0, green: 0.93, blue: 0.78)
    static let faceLow = Color(red: 0.96, green: 0.82, blue: 0.56)
    /// 侧面 / 描边：深棕黑，和深浅石头都拉得开
    static let side = Color(red: 0.13, green: 0.09, blue: 0.05)

    static let titleMax: CGFloat = 40
    static let titleMin: CGFloat = 26
    static let artistSize: CGFloat = 19

    /// 实际用的字体：环境变量 YD_CAPTION_FONT=round / lyric 可强制（截图对比用），默认圆体
    static func fontName(lyricFont: String) -> String {
        switch ProcessInfo.processInfo.environment["YD_CAPTION_FONT"] {
        case "lyric": return lyricFont
        case "round": return AppFonts.round
        default: return AppFonts.round
        }
    }

    @MainActor
    static func render(title: String, artist: String, font: String, width: CGFloat,
                       align: CoverResidentLayout.Align, key: String) -> Rendered? {
        // 一行放得下就一行（缩到 22pt 为止），再长就 22pt 两行
        let fit = LyricMetrics.fit(title, font: font, maxSize: titleMax, width: width - 8)
        let titleSize = max(titleMin, fit)
        let view = CaptionView(title: title, artist: artist, font: font, titleSize: titleSize,
                               twoLines: fit < titleMin, align: align)
            .frame(width: width, alignment: align == .center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
        let r = ImageRenderer(content: view)
        r.scale = 3
        r.isOpaque = false
        guard let raw = r.cgImage, let img = normalized(raw) else { return nil }
        return Rendered(image: img, key: key,
                        size: CGSize(width: CGFloat(img.width) / 3, height: CGFloat(img.height) / 3))
    }

    /// ImageRenderer 可能出 16 位 / 扩展色域的图，MTKTextureLoader 不认 → 统一重画成 8 位 sRGB 预乘 RGBA
    private static func normalized(_ img: CGImage) -> CGImage? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    private struct CaptionView: View {
        let title: String
        let artist: String
        let font: String
        let titleSize: CGFloat
        let twoLines: Bool
        let align: CoverResidentLayout.Align

        var body: some View {
            VStack(alignment: align == .center ? .center : .leading, spacing: 4) {
                Carved(text: title, font: .custom(font, size: titleSize), depth: 2, stroke: 1.0, gradient: true)
                    .lineLimit(twoLines ? 2 : 1)
                if !artist.isEmpty {
                    Carved(text: artist, font: .custom(font, size: CoverCaption.artistSize), depth: 1.2, stroke: 0.8,
                           gradient: false)
                        .lineLimit(1)
                        .opacity(0.92)
                }
            }
            .multilineTextAlignment(align == .center ? .center : .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
    }

    /// 一行立体字：先画一圈暗描边，再叠几层往右下错开的深色侧面，最上面是浅色字面
    private struct Carved: View {
        let text: String
        let font: Font
        let depth: CGFloat
        let stroke: CGFloat
        let gradient: Bool

        var body: some View {
            let t = Text(text).font(font)
            ZStack {
                // 描边：8 个方向各错 stroke
                ForEach(0..<8, id: \.self) { i in
                    let a = Double(i) * .pi / 4
                    t.foregroundStyle(CoverCaption.side.opacity(0.7))
                        .offset(x: cos(a) * stroke, y: sin(a) * stroke)
                }
                // 侧面：往右下一层层挤出去
                ForEach(1...4, id: \.self) { i in
                    let d = depth * CGFloat(i) / 4
                    t.foregroundStyle(CoverCaption.side.opacity(0.92))
                        .offset(x: d, y: d)
                }
                // 字面：细字体在水里会被扭得发虚 → 左右上下各错 0.5pt 叠一遍，加粗一点
                ForEach(0..<3, id: \.self) { i in
                    let o: CGSize = [CGSize(width: 0.5, height: 0), CGSize(width: 0, height: 0.5), .zero][i]
                    Group {
                        if gradient {
                            t.foregroundStyle(LinearGradient(colors: [CoverCaption.face, CoverCaption.faceLow],
                                                             startPoint: .top, endPoint: .bottom))
                        } else {
                            t.foregroundStyle(CoverCaption.face)
                        }
                    }
                    .offset(o)
                }
            }
            .padding(.trailing, depth + stroke)
            .padding(.bottom, depth + stroke)
        }
    }
}

/// 不画东西，只把「封面在不在水底、落在哪、字长什么样」同步给鱼池；顺带下发水面反光系数。
struct CoverSinkDriver: View {
    @ObservedObject var player: SongPlayer
    let controller: PondController
    let size: CGSize
    let pond: CGRect
    let camera: CGRect?
    let fold: Bool
    let lidOpen: Bool
    let font: String
    /// 半折叠 + 盖板 + 封面流：封面和歌名沉进下半屏水池（浏览态也留着）
    var foldFlow = false
    @AppStorage(CoverSink.storageKey) private var enabled = true
    @AppStorage(CoverSink.glareKey) private var glare = CoverSink.defaultGlare
    @AppStorage(CoverSink.rippleKey) private var ripple = CoverSink.defaultRipple
    @AppStorage(CoverSink.alignKey) private var alignRaw = CoverResidentLayout.Align.left.rawValue
    @AppStorage(GlassTiltMotion.glassTiltStyleKey) private var glassTiltStyle = "tile"
    @AppStorage(GlassTiltMotion.glassTiltFollowKey) private var glassTiltFollow = true
    @AppStorage(GlassTiltMotion.glassTiltSheenKey) private var glassTiltSheen = true
    @Environment(\.scenePhase) private var glassTiltPhase
    @ObservedObject private var flowMode = FoldFlowMode.shared
    /// 封面流浏览中光标那首（不是正在放的）：本地封面到手后水底就换成它
    @State private var browsePick: (id: String, url: URL, title: String, artist: String)?
    @State private var browseTask: Task<Void, Never>?
    /// 水底 CD 盒贴图（封面 + 下面一条书脊），key = 封面路径 + 歌名歌手
    @State private var boxArt: (key: String, url: URL)?

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: target, initial: true) { _, v in
                CoverSink.shared.apply(v, to: controller)
                GlassTiltMotion.shared.glassTiltSet(coverShown: v.shown)
            }
            .onChange(of: flowMode.cursor) { _, _ in browseFollow() }
            .onChange(of: flowMode.phase) { _, _ in browseFollow() }
            .onChange(of: glare, initial: true) { _, v in controller.surfaceGlare = Float(v) }
            .onChange(of: ripple, initial: true) { _, v in controller.coverRipple = Float(v) }
            .onChange(of: glassTiltStyle, initial: true) { _, _ in applyStyle() }
            .onChange(of: foldFlow, initial: true) { _, _ in applyStyle() }
            .onChange(of: glassTiltFollow, initial: true) { _, v in GlassTiltMotion.shared.glassTiltSet(follow: v) }
            .onChange(of: glassTiltSheen, initial: true) { _, v in controller.fishSheen = v }
            // 只有前台活跃才跟着倾斜：进后台、锁屏、拉下控制中心都停陀螺仪
            .onChange(of: glassTiltPhase, initial: true) { _, ph in
                GlassTiltMotion.shared.glassTiltSet(sceneActive: ph == .active)
            }
    }

    /// 半折叠封面流：水底封面一律画成跟上半屏一样的实体 CD 盒（往水里拉过去是同一个盒子）；其他场景按设置
    private func applyStyle() {
        // 半折叠水底跟外屏一样显示（不再单独画 CD 盒）
        let box = false
        controller.coverSolid = box
        controller.coverGlass = box || glassTiltStyle != "tile"
        GlassTiltMotion.shared.glassTiltAttach(controller)
        // CD 盒静静摆着：不开陀螺仪
        GlassTiltMotion.shared.glassTiltSet(isGlass: controller.coverGlass && !box)
    }

    private var boxKey: String {
        guard fold && foldFlow, let c = player.cover else { return "" }
        return "\(c.path)|\(player.title)|\(player.artist)"
    }

    private func buildBoxArt() async {
        let key = boxKey
        guard !key.isEmpty, let c = player.cover else { return }
        if boxArt?.key == key { return }
        let title = player.title, artist = player.artist
        guard let local = await CoverSink.localCover(c),
              let url = await CDBoxArt.make(cover: local, title: title, artist: artist) else { return }
        if key == boxKey { boxArt = (key, url) }
    }

    /// 浏览光标停 0.2 秒：预取那首（选源 + 下整首）。水底不跟着换，永远是正在放的那首
    private func browseFollow() {
        browseTask?.cancel()
        guard foldFlow, flowMode.browsing, player.queue.indices.contains(flowMode.cursor) else {
            browsePick = nil
            return
        }
        let i = flowMode.cursor
        guard i != player.index else { browsePick = nil; return }
        let song = player.queue[i]
        browseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, flowMode.cursor == i else { return }
            player.warmBrowse(around: i)
            // 封面也顺手落到本地：拉进水、开始放的那一下水底直接有图
            guard let remote = song.coverURL, let local = await CoverSink.localCover(remote) else { return }
            _ = local
        }
    }

    private var align: CoverResidentLayout.Align {
        if let e = ProcessInfo.processInfo.environment["YD_COVER_ALIGN"], let a = CoverResidentLayout.Align(rawValue: e) { return a }
        return CoverResidentLayout.Align(rawValue: alignRaw) ?? .left
    }

    private var target: CoverSink.Target {
        let geo = LidGeometry(size: size, state: LidState(open: true), topInset: 0, camera: camera,
                              screenRadius: LidGeometry.systemCorner)
        let closed = LidGeometry(size: size, state: LidState(open: false), topInset: 0, camera: camera,
                                 screenRadius: LidGeometry.systemCorner)
        let corner = LidGeometry.systemCorner
        let dockTop = size.height - max(6, corner - 41) - 82
        let a = align
        let cw = CoverResidentLayout.captionWidth(screenW: size.width)
        let pick: (id: String, url: URL, title: String, artist: String)? = nil
        let cap = enabled && (!fold || foldFlow)
            ? CoverSink.shared.caption(title: pick?.title ?? player.title, artist: pick?.artist ?? player.artist,
                                       font: CoverCaption.fontName(lyricFont: font), width: cw, align: a)
            : nil
        let hasSong = player.current != nil && player.cover != nil
        let l = fold && foldFlow
            ? CoverResidentLayout.foldPond(hasSong: hasSong, enabled: enabled, pond: pond,
                                           dockTop: dockTop, captionH: cap?.size.height ?? 0, align: a)
            : CoverResidentLayout.make(hasSong: hasSong, enabled: enabled,
                                       fold: fold, lidOpen: lidOpen, screenW: size.width, detailSide: geo.detailH,
                                       peekBottom: closed.peekH, openBottom: geo.openH, dockTop: dockTop,
                                       captionH: cap?.size.height ?? 0, align: a)
        var capRect = l.caption
        if let cap { capRect.size = cap.size }
        let boxURL: URL? = nil
        return CoverSink.Target(url: pick?.url ?? boxURL ?? player.cover, rect: l.cover.offsetBy(dx: -pond.minX, dy: -pond.minY), shown: l.shown,
                                caption: cap, captionRect: capRect.offsetBy(dx: -pond.minX, dy: -pond.minY),
                                captionShown: l.captionShown)
    }
}

/// 水底 CD 盒贴图：上面是正方形封面，下面拼一条书脊（高 = 边长 × 0.065，跟上半屏盒子同一个厚度），
/// 书脊和上半屏一样：封面主色压暗做底、左边一枚小封面、后面歌名 + 歌手。shader 把书脊贴在朝人那条侧边上。
enum CDBoxArt {
    static let depth: CGFloat = 0.065

    static func make(cover: URL, title: String, artist: String) async -> URL? {
        let name = "cdbox-\(abs("\(cover.path)|\(title)|\(artist)".hashValue)).png"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        return await Task.detached(priority: .utility) { () -> URL? in
            guard let data = try? Data(contentsOf: cover), let img = UIImage(data: data) else { return nil }
            // 正方形贴图（PondKit 会把封面裁成正方形）：上 side/(1+depth) 是封面，下面是书脊
            let total: CGFloat = 640, side = (total / (1 + depth)).rounded(), t = total - side
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
            let out = UIGraphicsImageRenderer(size: CGSize(width: total, height: total), format: fmt).image { ctx in
                img.draw(in: CGRect(x: 0, y: 0, width: total, height: side))
                // 书脊底色：封面平均色压暗（同 FoldShelfTone.spine）
                var px = [UInt8](repeating: 0, count: 4)
                if let cg = img.cgImage, let c1 = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                            space: CGColorSpaceCreateDeviceRGB(),
                                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    c1.interpolationQuality = .medium
                    c1.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                let r = CGFloat(px[0]) / 255, g = CGFloat(px[1]) / 255, b = CGFloat(px[2]) / 255
                UIColor(red: r * 0.62 + 0.05, green: g * 0.6 + 0.04, blue: b * 0.6 + 0.04, alpha: 1).setFill()
                let spine = CGRect(x: 0, y: side, width: total, height: t)
                ctx.fill(spine)
                let s = t * 0.72
                img.draw(in: CGRect(x: t * 0.16, y: side + (t - s) / 2, width: s, height: s))
                let label = artist.isEmpty ? title : "\(title)   \(artist)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: max(6, t * 0.46), weight: .medium),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.88),
                ]
                let ts = (label as NSString).size(withAttributes: attrs)
                (label as NSString).draw(with: CGRect(x: t * 0.16 + s + t * 0.35, y: side + (t - ts.height) / 2,
                                                      width: total - (t * 0.16 + s + t * 0.7), height: ts.height),
                                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
                // 两条棱：上亮下暗
                UIColor.white.withAlphaComponent(0.16).setFill(); ctx.fill(CGRect(x: 0, y: side, width: total, height: 1))
                UIColor.black.withAlphaComponent(0.35).setFill(); ctx.fill(CGRect(x: 0, y: total - 1, width: total, height: 1))
            }
            guard let png = out.pngData() else { return nil }
            try? png.write(to: dest)
            return dest
        }.value
    }
}
