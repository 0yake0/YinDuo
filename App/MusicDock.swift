import CodaCore
import SwiftUI

// MARK: - 液态玻璃

extension View {
    /// iOS 26+ 用系统液态玻璃，旧系统退回毛玻璃。
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            let g: Glass = interactive ? .regular.interactive() : .regular
            self.glassEffect(tint.map { g.tint($0) } ?? g, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    /// 底栏玻璃：**尺寸固定**（= 能到的最高高度），只让 mask 跟着当前高度走。
    /// 液态玻璃直接挂在一个高度每帧都变的容器上时，每换一次形状 render server 都要重新采样图层背景，
    /// 主线程在 CATransaction 提交时同步等 IOSurface 拷贝（拖动中实测占主线程 7.3% 的时间）。
    /// 固定尺寸后每帧只改一条 mask 路径，背景采样不再重算。
    /// 注意：不能「拖动时换一套实现」——中途切换会让 SwiftUI 重建这棵子树，正在进行的拖动手势
    /// 收不到 onEnded（面板会卡在半高），所以两种状态共用这一套。
    func dockGlass<S: Shape, H: Shape>(_ hole: H, mask: S, height: CGFloat, maxHeight: CGFloat) -> some View {
        self.background(alignment: .bottom) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: maxHeight)
                .liquidGlass(hole)
                .mask(alignment: .bottom) {
                    mask.frame(maxWidth: .infinity).frame(height: height)
                }
                .allowsHitTesting(false)
        }
    }
}

/// 平台色点：网易云红、QQ 绿、酷狗蓝、汽水青、波点黄。
enum Platform: String, CaseIterable {
    case netease, qq, kugou, qishui, bodian
    var name: String { ["netease": "网易云", "qq": "QQ", "kugou": "酷狗", "qishui": "汽水", "bodian": "波点"][rawValue]! }
    var color: Color {
        switch self {
        case .netease: .red
        case .qq: .green
        case .kugou: .blue
        case .qishui: .cyan
        case .bodian: .yellow
        }
    }
    /// 跟真实登录态走：汽水看 YDQishui，其余四家看核心账号表。
    @MainActor var connected: Bool { self == .qishui ? YDQishui.shared.isLoggedIn : YDPlatforms.shared.isLoggedIn(rawValue) }
}

// MARK: - 底部胶囊 + 上拉面板

/// 一块液态玻璃，三种高度：
/// - 胶囊：黑胶封面 / 歌名 + 进度 / 大播放键；
/// - 专辑卡：点黑胶，胶囊拉高露出专辑信息 + 喜欢 / 评论 / 转发；
/// - 详情面板：点歌名区或按住上沿横条往上拉（今天 / 搜索 / 歌手 / 我的）。
/// 正在播放那一行始终留在底部。
struct MusicDock: View {
    @ObservedObject var player: SongPlayer
    /// 面板可占的区域（半折时只占下半屏鱼池）。
    let area: CGRect
    let size: CGSize
    /// 外观设置页（鱼池与歌词样式），在面板里左推进入、右滑返回。
    let appearance: () -> AnyView
    /// 月亮按钮：进睡眠模式。
    var onSleep: () -> Void = {}
    @AppStorage(SleepMode.startMinuteKey) private var sleepStartMinute = SleepClock.defaultStartMinute
    /// 调试直达设置分类页：YD_SETTINGS=<分类> / YD_AGG=downloads / YD_PALETTE=1 / POND_PICKER=1 / POND_SFX_PAGE=1（后者再滚到「水声」一节），见 SettingsNav。
    private static let paletteOnLaunch = SettingsNav.openOnLaunch
    @State private var expanded = ProcessInfo.processInfo.environment["YD_PANEL"] == "1" || paletteOnLaunch || !AggExploreNav.shared.stack.isEmpty
    /// 面板内是否推进了外观页 / 待播清单；`backDrag` = 外观页 / 待播清单 / 歌单广场等推进页右滑跟手量。
    @State private var paletteOpen = paletteOnLaunch
    @State private var backDrag: CGFloat = 0
    /// 「今天」页底部入口推进来的歌单广场 / 排行榜（可多层：广场 → 歌单），见 AggExplorePage.swift。
    @ObservedObject private var explore = AggExploreNav.shared
    @State private var albumOpen = ProcessInfo.processInfo.environment["YD_ALBUM"] == "1"
    /// 手指拖动量（向下为正）。
    @State private var drag: CGFloat = 0
    @State private var showComments = false
    @State private var showFX = ProcessInfo.processInfo.environment["YD_FX"] == "1"
    /// 点黑胶：封面沉入水底（默认）/ 弹出专辑卡（旧版）。长按黑胶、点水底封面都能打开专辑卡
    @ObservedObject private var sink = CoverSink.shared
    /// 听歌模式：鱼池停掉，整屏换成半折叠上半屏那套（两边专辑、中间歌词）。点黑胶切换
    @AppStorage(ListenMode.key) private var listenMode = false
    /// 长按菜单 / 待播清单：菜单浮层、提示条、去歌手专辑页、外观页里再推一层待播清单。
    @ObservedObject private var songMenu = SongMenuCenter.shared
    /// 设置 Tab 推进来的分类：决定推进页的标题和内容（nil = 旧版整张外观表单）。
    @ObservedObject private var settingsNav = SettingsNav.shared
    /// 待播清单在排序中：面板拖动手势整个让开，拖把手不会把面板拉下来。
    @State private var queueEditing = false
    /// 展开后在列表上一滑就自动撑高的那一档（比展开再高一点，浏览更宽）。
    @State private var lifted = false

    /// 当前屏幕圆角（内外屏不同，实时读）。
    @State private var screenRadius: CGFloat = 55
    /// 胶囊高度；两端半圆半径 = 高/2。
    private let collapsedH: CGFloat = 82
    private let albumCardH: CGFloat = 196
    /// 四周等距内缩 = 屏幕圆角 − 胶囊半径：胶囊两端的半圆正好跟屏幕圆角同心。
    private var inset: CGFloat { max(6, screenRadius - collapsedH / 2) }
    private var cornerR: CGFloat { screenRadius - inset }
    /// 摆法：外屏（窄，一列）/ 内屏（竖屏、横屏同一套：底部上拉，内容两列）。
    private var pose: PanelPose { PanelPose(size: size, area: area) }
    private var expandedH: CGFloat { min(area.height - 40, max(440, size.height * 0.68)) }
    /// 撑高那一档：展开后在列表上滑一下就到这。外屏窄，几乎撑满整屏（只让出状态栏）；
    /// 内屏 0.85 屏，不盖住上面的 CD 架。
    private var liftedH: CGFloat {
        switch pose {
        case .outer: min(area.height - 10, max(expandedH + 40, size.height - 58))
        case .inner: min(area.height - 10, max(expandedH + 40, size.height * 0.85))
        }
    }
    private var dockW: CGFloat { size.width - inset * 2 }
    /// 玻璃固定尺寸要用到的最高点（拖过头那 30pt 也要盖住）。
    private var maxReachH: CGFloat { max(liftedH, expandedH + 30) }
    private var restH: CGFloat { lifted ? liftedH : expanded ? expandedH : albumOpen ? collapsedH + albumCardH : collapsedH }
    private var height: CGFloat { min(maxReachH, max(collapsedH - 10, restH - drag)) }
    /// 0 = 胶囊，1 = 全展开
    private var progress: CGFloat { max(0, min(1, (height - collapsedH) / (expandedH - collapsedH))) }
    private var albumProgress: CGFloat { albumOpen && !expanded ? max(0, min(1, (height - collapsedH) / albumCardH)) : 0 }
    private var open: Bool { expanded || albumOpen }
    /// 玻璃最大高度（= height 的上限）：拖动期间玻璃按这个固定尺寸画，只换 mask。
    private var glassMaxH: CGFloat { maxReachH }

    var body: some View {
        let shape = DockShape(radius: cornerR)
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.22 * max(progress, albumProgress * 0.5))
                .ignoresSafeArea()
                .allowsHitTesting(open)
                .onTapGesture { collapse() }
            VStack(spacing: 0) {
                if expanded || (!albumOpen && progress > 0.02) {
                    panelPages
                        // 淡入按 5% 步进：每帧都换 opacity 会让整块面板反复离屏合成。
                        .opacity(Double(min(20, (progress * 1.6 * 20).rounded())) / 20)
                        .allowsHitTesting(expanded)
                        .background(gestureProbe)
                } else if albumOpen {
                    AlbumCard(player: player, dockCornerRadius: cornerR, comments: { showComments = true })
                        .frame(height: albumCardH)
                        .opacity(Double(min(1, albumProgress * 1.4)))
                }
                NowCapsule(player: player, height: collapsedH, dockWidth: dockW,
                           onCover: { withAnimation(.easeInOut(duration: 0.5)) { listenMode.toggle() } },
                           onCoverLong: { set(album: !albumOpen) },
                           onInfo: { open ? collapse() : set(panel: true) },
                           onQuality: { showFX = true },
                           onRollerLong: { if let s = player.current { songMenu.present(s, fromDock: true) } },
                           stretch: stretch)
            }
            // 专辑卡自己为封面和上沿留等距内边距；额外的 16pt 只给全展开面板。
            .padding(.top, expanded ? 16 : 0)
            .frame(width: dockW, height: height, alignment: .bottom)
            .overlay(alignment: .top) { handle }
            .clipShape(shape)
            // 玻璃在滚轮位置抠出通孔，孔里透出鱼池；内容只按外形裁，滚筒画在孔里。
            .dockGlass(RollerHoleDockShape(radius: cornerR, rowHeight: collapsedH, pad: 8,
                                           rollerWidth: CapsulePaging.rollerWidth(dockWidth: dockW,
                                                                                  controlHeight: collapsedH - 16,
                                                                                  coverWidth: collapsedH - 16)),
                       mask: shape, height: height, maxHeight: glassMaxH)
            .padding(.bottom, inset)
            .overlay(alignment: .topTrailing) { sleepMoon }
            SongMenuOverlay(player: player, width: size.width - inset * 2, bottom: inset + collapsedH + 10)
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .foregroundStyle(.white)
        .background(ScreenCornerReader(radius: $screenRadius).allowsHitTesting(false))
        .onChange(of: sink.albumRequest) { _, _ in set(album: true) }
        // 菜单里点了「去歌手页 / 去专辑页」：展开面板回主页（MusicPanel 切到歌手 Tab 接走路由）
        .onChange(of: songMenu.pendingRoute) { _, r in if r != nil { set(panel: true) } }
        .onChange(of: songMenu.queueOpen) { _, open in if open && !expanded { set(panel: true) } }
        .sheet(isPresented: $showFX) { EffectsSheet(player: player) }
        .sheet(isPresented: $showComments) {
            if let song = player.current { CommentsSheet(song: song, total: player.info?.commentCount ?? 0) }
        }
    }

    /// 胶囊右上方的小月亮：点了进睡眠模式。只在胶囊收起、且处在夜晚时段 [开始时间, 次日 05:00) 时出现；
    /// 每分钟对一次表，跨时段自己出现 / 消失。
    private var sleepMoon: some View {
        TimelineView(.everyMinute) { ctx in
            sleepMoonButton(night: SleepClock.isNight(minute: SleepClock.minuteOfDay(ctx.date), start: sleepStartMinute))
        }
    }

    @ViewBuilder private func sleepMoonButton(night: Bool) -> some View {
        if night && !open && drag == 0 {
            Button(action: onSleep) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.95, green: 0.82, blue: 0.6))
                    .frame(width: 40, height: 40)
                    .liquidGlass(Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.trailing, inset + 4)
            .offset(y: -48)
            .accessibilityLabel("睡眠模式")
            .transition(.opacity)
        }
    }

    /// 胶囊上沿的横条：拖它拉高 / 压回。展开后整行（含横条）由 `gestureProbe` 接管拖动，这里只留点按。
    private var handle: some View {
        Capsule().fill(.white.opacity(0.8))
            .frame(width: 36, height: 4)
            .frame(width: 120, height: 14)
            .contentShape(Rectangle())
            .gesture(stretch, including: expanded ? .none : .all)
            .onTapGesture { expanded ? collapse() : set(panel: true) }
    }

    /// 面板内两页：主面板（今天/搜索/歌手/我的）和外观页；整页 push——主面板整页左滑出，外观页从右边整页滑入，中途各露一半。
    private var panelPages: some View {
        GeometryReader { g in
            let w = g.size.width
            let back = min(max(backDrag, 0), w)
            let pages = explore.stack
            let covered = paletteOpen || !pages.isEmpty
            ZStack(alignment: .top) {
                // 主面板：被推进页盖住时整页左移；右滑时只有最上一层下面那页跟着回来。
                MusicPanel(player: player, onClose: { collapse() }, onPalette: { pushPalette(true) })
                    .environment(\.panelColumns, pose == .inner ? 2 : 1)
                    .offset(x: covered ? -(w - (paletteOpen || pages.count == 1 ? back : 0)) : 0)
                    .allowsHitTesting(!covered)
                    .accessibilityHidden(covered)
                // 歌单广场 / 排行榜 / 歌单详情：一层压一层，下面的留着（保住滚动位置和所选分类）。
                ForEach(Array(pages.enumerated()), id: \.element.key) { i, route in
                    let top = i == pages.count - 1
                    // 被盖住的下层页透明掉：液态玻璃 chip 会越过 clipped() 在左缘漏一条边。右滑时紧挨的那页再露出来。
                    let peek = i == pages.count - 2 && back > 0
                    AggExplorePage(player: player, route: route, played: { collapse() }, back: { explore.pop() })
                        .offset(x: top ? back : -(w - (peek ? back : 0)))
                        .opacity(top || peek ? 1 : 0)
                        .allowsHitTesting(top)
                        .accessibilityHidden(!top)
                        .transition(.move(edge: .trailing))
                        .zIndex(Double(i + 1))
                }
                if paletteOpen {
                    appearancePage
                        .offset(x: songMenu.queueOpen ? -(w - back) : back)
                        .allowsHitTesting(!songMenu.queueOpen)
                        .accessibilityHidden(songMenu.queueOpen)
                        .transition(.move(edge: .trailing))
                        .zIndex(100)
                }
                if songMenu.queueOpen {
                    queuePage
                        .offset(x: back)
                        .transition(.move(edge: .trailing))
                        .zIndex(101)
                }
            }
            .frame(width: w, height: g.size.height)
            .clipped()
        }
    }

    /// 设置分类页：Tab 条那一行换成「‹ 分类名」标题栏 + 该分类的设置（表单底透明，露出同一块玻璃）。
    /// 下载管理直接放 AggDownloadsPage；其余分类是同一份 PondPickerForm 按分类过滤。
    private var appearancePage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { pushPalette(false) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text(settingsNav.category?.title ?? "外观设置").font(.system(size: 17, weight: .bold))
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paletteBack")
                Spacer()
            }
            .padding(.horizontal, 20)
            Group {
                if settingsNav.category == .downloads {
                    ScrollView {
                        AggDownloadsPage(player: player, played: { collapse() })
                            .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                    .scrollIndicators(.hidden)
                } else if settingsNav.category == .notices {
                    SettingsNoticesPage()
                } else if settingsNav.category == .about {
                    SettingsAboutPage()
                } else {
                    appearance()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
    }

    /// 待播清单页：从外观设置里「待播清单」再左推一层；‹ / 右滑回外观设置。
    private var queuePage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { pushQueue(false) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text("待播清单").font(.system(size: 17, weight: .bold))
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("queueBack")
                Spacer()
            }
            .padding(.horizontal, 20)
            PlayQueuePage(player: player, editing: $queueEditing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
    }

    /// 整行下拉 / 列表到顶再拉 / 外观页右滑返回，全部走一个 UIKit 拖动识别器（见 PanelGestures.swift）。
    private var gestureProbe: some View {
        PanelGestureProbe(
            // 设置页不开右滑返回：里面一堆滑块，横拉总误触返回（左上角有返回键）
            enabled: expanded && !queueEditing, backEnabled: songMenu.queueOpen || (!paletteOpen && !explore.stack.isEmpty), topExtra: 16,
            onPull: { drag = PanelGestureRules.follow($0) },
            onPullEnd: { projected in
                if restH - projected > (collapsedH + expandedH) / 2 { set(panel: true) } else { collapse() }
            },
            onBack: { backDrag = $0; if !paletteOpen { explore.swiping() } },
            onBackEnd: { projected in
                let goBack = PanelGestureRules.shouldGoBack(projected: projected, width: dockW)
                if songMenu.queueOpen { pushQueue(!goBack); return }
                if paletteOpen { pushPalette(!goBack); return }
                explore.swiping()
                withAnimation(AggExploreNav.animation) {
                    if goBack { explore.popLast() }
                    backDrag = 0
                }
            },
            onScroll: { liftForScroll() })
        .allowsHitTesting(false)
    }

    private func pushQueue(_ open: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            if open { paletteOpen = true; if settingsNav.category == nil || [.downloads, .notices, .about].contains(settingsNav.category!) { settingsNav.category = .play } }
            songMenu.queueOpen = open
            backDrag = 0
        }
    }

    private func pushPalette(_ open: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
            paletteOpen = open
            backDrag = 0
        }
    }

    private var stretch: AnyGesture<Void> {
        AnyGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                let projected = restH - v.predictedEndTranslation.height
                if projected > (collapsedH + expandedH) / 2 { set(panel: true) }
                else if albumOpen && !expanded && projected > collapsedH + albumCardH / 2 { set(album: true) }
                else { collapse() }
            }
            .map { _ in () })
    }

    /// 展开后在列表上一滑：自动撑高一档（不用再拽把手）。只在展开、还没撑高时触发。
    private func liftForScroll() {
        guard PanelGestureRules.shouldLift(mode: .watch, expanded: expanded, lifted: lifted) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { lifted = true }
    }

    private func set(panel: Bool = false, album: Bool = false) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            expanded = panel
            albumOpen = album && !panel
            drag = 0
            lifted = false
            // 收起后再展开回到原来的页（外观页不留着）
            if !panel { paletteOpen = false; songMenu.queueOpen = false; queueEditing = false; backDrag = 0 }
        }
    }

    private func collapse() { set() }

}

/// 读当前窗口所在屏幕的圆角半径（系统没公开接口，读私有值；读不到按 55pt）。
/// 折叠屏内外屏圆角不同，所以跟着窗口所在的屏走，屏幕切换会重新读。
struct ScreenCornerReader: UIViewRepresentable {
    @Binding var radius: CGFloat
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.onChange = { r in DispatchQueue.main.async { if radius != r { radius = r } } }; return v }
    func updateUIView(_ v: Probe, context: Context) { v.report() }
    final class Probe: UIView {
        var onChange: ((CGFloat) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        func report() {
            guard let screen = window?.windowScene?.screen ?? window?.screen else { return }
            let key = ["_display", "Corner", "Radius"].joined()
            let r = (screen.value(forKey: key) as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 55
            onChange?(r)
        }
    }
}

/// 面板外形：四角统一半径（= 屏幕圆角 − 内缩），高度不够时自动收成胶囊。
struct DockShape: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(radius, rect.height / 2, rect.width / 2), style: .continuous).path(in: rect)
    }
}

enum CapsulePaging {
    static func isVertical(_ delta: CGSize) -> Bool {
        abs(delta.height) > abs(delta.width) * 1.25
    }

    static func direction(_ delta: CGSize, projectedY: CGFloat, page: CGFloat) -> Int {
        let y = delta.height
        guard isVertical(delta) else { return 0 }
        let flick = abs(y) >= 18 && y * projectedY > 0 && abs(projectedY) >= page * 0.68
        guard abs(y) >= page * 0.46 || flick else { return 0 }
        return y < 0 ? 1 : -1
    }

    static func offset(_ delta: CGSize, page: CGFloat, hasNeighbor: Bool) -> CGFloat {
        guard isVertical(delta) else { return 0 }
        let y = max(-page, min(page, delta.height))
        return hasNeighbor ? y : y * 0.25
    }

    static func rollerAngle(_ delta: CGSize) -> CGFloat {
        guard isVertical(delta) else { return 0 }
        return max(-1.2, min(1.2, delta.height * 0.027))
    }

    static func rollerWidth(dockWidth: CGFloat, controlHeight: CGFloat, coverWidth: CGFloat) -> CGFloat {
        // 16pt 横向内边距 + 两处 12pt 间隔；曲目信息优先保留 112pt。
        let budget = dockWidth - coverWidth - 40 - 112
        return max(controlHeight, min(controlHeight * 2.7, dockWidth * 0.36, budget))
    }

    /// Visible side of the drum: vertical positions on the curved face compress near its rim.
    static func rollerProjection(_ theta: CGFloat) -> (offset: CGFloat, facing: CGFloat)? {
        guard abs(theta) < .pi / 2 else { return nil }
        return (sin(theta), cos(theta))
    }
}

/// 胶囊和滚轮轴固定，黑胶、歌名、进度和歌手在里面像短视频一样垂直翻页。
struct NowCapsule: View {
    @ObservedObject var player: SongPlayer
    var height: CGFloat = 82
    let dockWidth: CGFloat
    var onCover: () -> Void = {}
    var onCoverLong: () -> Void = {}
    @State private var coverLongFired = false
    var onInfo: () -> Void = {}
    var onQuality: () -> Void = {}
    /// 长按滚筒：弹当前这首的液态玻璃菜单。
    var onRollerLong: () -> Void = {}
    var stretch: AnyGesture<Void>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageOffset: CGFloat = 0
    @State private var settling = false
    @State private var dragOrigin: String?
    /// 封面到胶囊边的距离（四周相等才同心）。
    private let pad: CGFloat = 8

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ForEach(pageIndices, id: \.self) { i in
                    let active = i == player.index
                    songPage(index: i, active: active)
                        .offset(y: CGFloat(i - player.index) * height + pageOffset)
                        .allowsHitTesting(active && pageOffset == 0 && !settling)
                        .accessibilityHidden(!active)
                }
            }
            .frame(height: height)
            .clipped()
            SwipePlayButton(player: player, size: height - pad * 2,
                            width: CapsulePaging.rollerWidth(dockWidth: dockWidth, controlHeight: height - pad * 2, coverWidth: height - pad * 2),
                            pageHeight: height,
                            onDrag: follow, onPage: finish, onCancel: cancelDrag, onLong: onRollerLong)
                .allowsHitTesting(!settling)
        }
        .padding(.horizontal, pad)
        .frame(height: height)
        .onChange(of: player.current?.id) { _, id in
            if let dragOrigin, dragOrigin != id, !settling { cancelDrag() }
        }
    }

    private var pageIndices: [Int] {
        guard player.hasQueue else { return [player.index] }
        return (-1...1).map { player.index + $0 }.filter { player.queue.indices.contains($0) }
    }

    private func songPage(index: Int, active: Bool) -> some View {
        let song = player.queue.indices.contains(index) ? player.queue[index] : nil
        let live = active && (song == nil || player.isCurrentTrackLoaded)
        return HStack(spacing: 12) {
            // 点 = 听歌模式；长按 = 专辑卡（长按成立后松手那一下不再算点）
            Button(action: { if coverLongFired { coverLongFired = false } else { onCover() } }) {
                VinylDisc(url: live ? (player.cover ?? song?.coverURL) : song?.coverURL,
                          size: height - pad * 2, playing: live && player.animating)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                coverLongFired = true; onCoverLong()
            })
            // 歌名行、歌手行固定等高，进度条正好落在行中线，跟滚筒销钉一条水平线（DockTrackLayout）。
            VStack(alignment: .leading, spacing: DockTrackLayout.spacing) {
                HStack(spacing: 6) {
                    Text(live ? player.title : (song?.title ?? player.title))
                        .font(.system(size: 16, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    if live { qualityChip }
                    if active { AggListeningModeChip(player: player) }   // 取源中也显示当前模式
                    Spacer(minLength: 0)
                    if active && player.loadingText != nil { ProgressView().tint(.white).scaleEffect(0.65).frame(width: 14, height: 14) }
                }
                .frame(height: DockTrackLayout.lineRow, alignment: .bottom)
                if live {
                    Scrubber(player: player)
                    subtitle
                        .frame(maxWidth: .infinity, minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .topLeading)
                } else {
                    // 非当前页的占位进度线：跟 Scrubber 同粗同位置，翻页滑进来时不跳。
                    Capsule().fill(.white.opacity(0.2)).frame(height: DockTrackLayout.track)
                        .overlay(alignment: .leading) {
                            Circle().fill(.white).frame(width: DockTrackLayout.knob, height: DockTrackLayout.knob)
                        }
                        .frame(height: DockTrackLayout.scrubberHeight)
                    Text(song?.artist ?? "")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: DockTrackLayout.lineRow, maxHeight: DockTrackLayout.lineRow, alignment: .topLeading)
                }
            }
            .frame(height: DockTrackLayout.stackHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onInfo)
            .simultaneousGesture(stretch ?? AnyGesture(TapGesture().map { _ in () }))
        }
        .frame(height: height)
    }

    private func follow(_ delta: CGSize) {
        guard !settling else { return }
        if abs(delta.height) > 5, CapsulePaging.isVertical(delta), dragOrigin == nil {
            dragOrigin = player.current?.id
        }
        let step = delta.height < 0 ? 1 : -1
        pageOffset = CapsulePaging.offset(delta, page: height, hasNeighbor: player.queue.indices.contains(player.index + step))
    }

    private func finish(_ step: Int) {
        guard !settling else { return }
        let origin = player.current?.id
        guard step != 0, dragOrigin == nil || dragOrigin == origin else { cancelDrag(); return }
        let target = player.index + step
        guard player.queue.indices.contains(target) else {
            cancelDrag()
            // 保留推荐流到末尾的续页行为，但不伪造下一首的预览。
            if step > 0 && player.hasQueue { player.nextSong() }
            return
        }
        let targetID = player.queue[target].id
        settling = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.23), completionCriteria: .logicallyComplete) {
            pageOffset = -CGFloat(step) * height
        } completion: {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if origin == player.current?.id, player.queue.indices.contains(target), player.queue[target].id == targetID {
                    player.jump(to: target)
                }
                pageOffset = 0
                dragOrigin = nil
                settling = false
            }
        }
    }

    private func cancelDrag() {
        guard !settling else { return }
        dragOrigin = nil
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) { pageOffset = 0 }
    }

    /// 第二行：歌手 · 词 X · 曲 Y（取源中 / 出错时显示状态）。
    private var subtitle: some View {
        let status = player.loadingText ?? player.errorText ?? player.noticeText
        var parts = [player.artist]
        let lyricist = player.info?.lyricist.nonEmpty ?? player.lyricCredits.lyricist.nonEmpty
        let composer = player.info?.composer.nonEmpty ?? player.lyricCredits.composer.nonEmpty
        if let lyricist, lyricist == composer { parts.append("词曲 \(lyricist)") } else {
            if let lyricist { parts.append("词 \(lyricist)") }
            if let composer { parts.append("曲 \(composer)") }
        }
        return Text(status ?? parts.joined(separator: "  ·  "))
            .font(.system(size: 12))
            .foregroundStyle(status != nil && player.loadingText == nil ? .orange : .white.opacity(0.65))
            .lineLimit(1)
    }

    /// 音质 / 音效角标：显示实际档位（+ 当前音效名）；点开是「音质 / 音效」面板。
    @AppStorage("qishuiGear") private var gear = ""
    @ViewBuilder private var qualityChip: some View {
        if !player.qualityLabel.isEmpty {
            let picked = player.gears.first { $0.key == gear }
            let fxName = player.activeEffect == nil ? nil : player.effectCatalog?.preset(player.effectKey)?.title
            let text = (picked?.title ?? player.qualityLabel) + (fxName.map { " · \($0)" } ?? "")
            let gold = picked?.isPremium == true || fxName != nil || player.qualityLabel.hasPrefix("Hi-Res") || player.qualityLabel.hasPrefix("无损")
            Button(action: onQuality) {
                Text(text)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(gold ? .yellow : .white.opacity(0.85))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.35), lineWidth: 0.8))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(!player.hasQueue)
        }
    }

    static func short(_ n: Int) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 1e8) }
        if n >= 10_000 { return String(format: n >= 100_000 ? "%.0fw" : "%.1fw", Double(n) / 1e4) }
        return "\(n)"
    }
}

/// 整个轮面可按也可滚；刻字与滚花随轮面转动，轮轴和光照固定。
struct SwipePlayButton: View {
    @ObservedObject var player: SongPlayer
    let size: CGFloat
    let width: CGFloat
    let pageHeight: CGFloat
    let onDrag: (CGSize) -> Void
    let onPage: (Int) -> Void
    let onCancel: () -> Void
    var onLong: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: CGFloat = 0
    @State private var armed: Int = 0
    @GestureState private var pressed = false
    /// 长按判定（RollerLongPress）：按下起计时，按满 0.5s 且没挪过 8pt 才算；成立后这一按不再播放/暂停、不再切歌。
    @State private var holdTask: Task<Void, Never>?
    @State private var holdMoved = false
    @State private var longFired = false


    var body: some View {
        MechanicalRoller(angle: angle, playing: player.isPlaying, depressed: pressed && armed == 0 && abs(angle) < 0.12,
                         holeInset: RollerHole.inset(rowHeight: pageHeight, controlHeight: size))
        .frame(width: width, height: size)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($pressed) { _, down, _ in down = true }
                .onChanged { v in
                    if longFired { return }
                    if holdTask == nil && !holdMoved && !longFired { startHold() }
                    if !RollerLongPress.stillHolding(v.translation) {
                        holdMoved = true
                        holdTask?.cancel(); holdTask = nil
                    }
                    let dy = v.translation.height
                    angle = reduceMotion ? 0 : CapsulePaging.rollerAngle(v.translation)
                    onDrag(v.translation)
                    let step = CapsulePaging.direction(v.translation, projectedY: dy, page: pageHeight)
                    let a = player.queue.indices.contains(player.index + step) ? step : 0
                    if a != armed {
                        if a != 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                        armed = a
                    }
                }
                .onEnded { v in
                    holdTask?.cancel(); holdTask = nil
                    holdMoved = false
                    if longFired {
                        longFired = false
                        onPage(0)
                        recenter()
                        return
                    }
                    let moved = !RollerLongPress.stillHolding(v.translation)
                    let step = CapsulePaging.direction(v.translation, projectedY: v.predictedEndTranslation.height, page: pageHeight)
                    if step != 0, step != armed, player.queue.indices.contains(player.index + step) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    onPage(step)
                    if !moved { UIImpactFeedbackGenerator(style: .light).impactOccurred(); player.toggle() }
                    recenter()
                }
        )
        .onChange(of: pressed) { _, down in
            if !down { holdTask?.cancel(); holdTask = nil; holdMoved = false; longFired = false; recenter(); onCancel() }
        }
        .accessibilityElement()
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        .accessibilityHint("向上滚下一首，向下滚上一首")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { player.toggle() }
        .accessibilityAction(named: "下一首") { onPage(1) }
        .accessibilityAction(named: "上一首") { onPage(-1) }
        .accessibilityAction(named: "更多（加入歌单、去歌手页…）") { onLong() }
    }

    private func startHold() {
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(RollerLongPress.duration))
            guard !Task.isCancelled, !holdMoved else { return }
            longFired = true
            holdTask = nil
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.spring(response: 0.27, dampingFraction: 0.78)) { angle = 0; armed = 0 }
            onDrag(.zero)
            onLong()
        }
    }

    private func recenter() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.27, dampingFraction: 0.78)) {
            angle = 0
            armed = 0
        }
    }
}

/// 滚筒长按判定（纯规则，单测 scripts/test-queue-menu.sh）：按满 0.5s，期间手指移动不超过 8pt（同点按的「没动」阈值）。
enum RollerLongPress {
    static let duration: Double = 0.5
    static let slop: CGFloat = 8
    /// 手指还算「按着没动」。
    static func stillHolding(_ t: CGSize) -> Bool { abs(t.width) <= slop && abs(t.height) <= slop }
    /// 松手时这一按算什么：长按已触发 = 菜单（不切歌不暂停）；没动 = 点按播放/暂停；动了 = 交给翻页判定。
    enum Outcome: Equatable { case menu, toggle, page }
    static func outcome(held: Double, translation: CGSize) -> Outcome {
        guard stillHolding(translation) else { return .page }
        return held >= duration ? .menu : .toggle
    }
}
