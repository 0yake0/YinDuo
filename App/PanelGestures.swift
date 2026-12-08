import SwiftUI
import UIKit

// 展开面板的统一手势：
// - 整行下拉：面板顶部（把手 + Tab 条那一行）任意位置竖向拖 = 拖面板；
// - 滚到顶再拉 = 收起：面板里任何竖向列表（今天/搜索/歌手/我的，新旧版，外观页的 Form）在顶部继续往下拉，面板跟手下移；
// - 外观页右滑返回：外观页任意位置横向右划，跟手，可中途取消。
// 做法：在面板背后放一个不吃点击的探针，往根宿主视图挂一个 UIPanGestureRecognizer，
// 只在面板矩形内收触摸、只在判定成立时才 begin，begin 后掐掉手指下那个列表的滚动，跟系统 sheet 同一套路。

/// 纯规则（单测见 scripts/test-panel-gestures.sh）。
enum PanelGestureRules {
    /// pull = 拖面板；back = 外观页右滑返回；watch = 列表正常滚，盯着它滚到顶后再往下拉时转成 pull。
    enum Mode: Equatable { case none, pull, back, watch }

    /// 手势起步时判定归谁：
    /// - 外观页且横向右划为主 → 返回；
    /// - 竖向为主：手指下没有列表（Tab 条/把手/空白）上下都直接拖面板；
    ///   手指下有竖向列表：在顶且往下拉 → 拖面板，否则让列表滚、盯着（watch）；
    /// - 其余（横向滑货架等）不管。
    static func mode(dx: CGFloat, dy: CGFloat, backEnabled: Bool, inScroll: Bool, atTop: Bool) -> Mode {
        if backEnabled && dx > 0 && abs(dx) > abs(dy) * 1.2 { return .back }
        guard abs(dy) > abs(dx) else { return .none }
        if inScroll { return dy > 0 && atTop ? .pull : .watch }
        return .pull
    }

    /// watch 中：列表回到顶、手指还在往下走 → 接管。
    static func shouldTakeOver(atTop: Bool, velocityY: CGFloat) -> Bool {
        atTop && velocityY > 0
    }

    /// 面板展开后手指在列表上一滑（watch：手指下有列表、不是「在顶下拉」）→ 自动撑高一档，
    /// 不用再拽把手，浏览时空间更大。收起 / 已经在高层 / 拖着面板时都不触发。
    static func shouldLift(mode: Mode, expanded: Bool, lifted: Bool) -> Bool {
        expanded && !lifted && mode == .watch
    }

    /// 面板跟手位移：往下 1:1，往上（已经全展开）橡皮筋阻尼。
    static func follow(_ dy: CGFloat) -> CGFloat {
        dy >= 0 ? dy : -30 * (1 - 1 / (1 + -dy / 60))
    }

    /// 松手后的投影位移（≈ SwiftUI predictedEndTranslation）。
    static func project(_ translation: CGFloat, velocity: CGFloat) -> CGFloat {
        translation + velocity * 0.25
    }

    /// 外观页右滑：投影超过 40% 宽就返回，否则弹回。
    static func shouldGoBack(projected: CGFloat, width: CGFloat) -> Bool {
        projected > width * 0.4
    }

    /// 列表是否在顶（含橡皮筋下拉中）。
    static func atTop(offsetY: CGFloat, insetTop: CGFloat) -> Bool {
        offsetY <= -insetTop + 1
    }

    /// 横向货架：内容只横向超出，不算竖向列表。
    static func isHorizontalOnly(content: CGSize, bounds: CGSize) -> Bool {
        content.width > bounds.width + 1 && content.height <= bounds.height + 1
    }

    /// 推进页右滑返回时，手指落在横向货架（分类 chips / 平台 Tab）上且货架还能往左滚 → 让货架滚，不返回；
    /// 货架已在最左才返回（同系统导航栈）。
    static func shelfKeepsSwipe(offsetX: CGFloat, insetLeft: CGFloat) -> Bool {
        offsetX > -insetLeft + 1
    }
}

/// 挂在面板背后的探针（自身零交互）。`topExtra`：面板矩形往上多算的高度（把手那一条）。
struct PanelGestureProbe: UIViewRepresentable {
    var enabled: Bool
    var backEnabled: Bool
    var topExtra: CGFloat = 0
    var onPull: (CGFloat) -> Void
    var onPullEnd: (_ projected: CGFloat) -> Void
    var onBack: (CGFloat) -> Void
    var onBackEnd: (_ projected: CGFloat) -> Void
    /// 面板展开后手指在列表上开始滑动（没在顶下拉）：用来自动把面板撑高一档。
    var onScroll: (() -> Void)? = nil

    func makeCoordinator() -> PanelGestureCoordinator { PanelGestureCoordinator() }

    func makeUIView(context: Context) -> PanelGestureProbeView {
        let v = PanelGestureProbeView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.coordinator = context.coordinator
        context.coordinator.probe = v
        context.coordinator.config = self
        return v
    }

    func updateUIView(_ v: PanelGestureProbeView, context: Context) {
        context.coordinator.config = self
        context.coordinator.attach()
    }

    static func dismantleUIView(_ v: PanelGestureProbeView, coordinator: PanelGestureCoordinator) {
        coordinator.detach()
    }
}

final class PanelGestureProbeView: UIView {
    weak var coordinator: PanelGestureCoordinator?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator?.attach()
    }
}

final class PanelGestureCoordinator: NSObject, UIGestureRecognizerDelegate {
    var config: PanelGestureProbe?
    weak var probe: UIView?
    private weak var host: UIView?
    private var mode = PanelGestureRules.Mode.none
    private weak var scroll: UIScrollView?

    private lazy var pan: UIPanGestureRecognizer = {
        let p = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
        p.delegate = self
        p.maximumNumberOfTouches = 1
        p.name = "PanelGesture"
        return p
    }()

    func attach() {
        guard let probe, probe.window != nil else { return }
        var v: UIView = probe
        while let s = v.superview, !(s is UIWindow) { v = s }
        if host === v { return }
        detach()
        v.addGestureRecognizer(pan)
        host = v
    }

    func detach() {
        host?.removeGestureRecognizer(pan)
        host = nil
    }

    /// 面板在宿主里的矩形（含上方把手那条）。
    private var panelRect: CGRect? {
        guard let probe, let host, probe.window != nil else { return nil }
        var r = probe.convert(probe.bounds, to: host)
        let extra = config?.topExtra ?? 0
        r.origin.y -= extra
        r.size.height += extra
        return r
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let c = config, c.enabled, let host, let r = panelRect else { return false }
        return r.contains(touch.location(in: host))
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let c = config, c.enabled, let host else { return false }
        let t = pan.translation(in: host)
        let now = pan.location(in: host)
        let start = CGPoint(x: now.x - t.x, y: now.y - t.y)
        let sv = Self.verticalScroll(at: start, in: host)
        let top = sv.map { PanelGestureRules.atTop(offsetY: $0.contentOffset.y, insetTop: $0.adjustedContentInset.top) } ?? true
        // 用速度兜底方向判断（起步那几 pt 的位移有时几乎为零）
        let v = pan.velocity(in: host)
        let dx = abs(t.x) + abs(t.y) < 2 ? v.x : t.x
        let dy = abs(t.x) + abs(t.y) < 2 ? v.y : t.y
        mode = PanelGestureRules.mode(dx: dx, dy: dy, backEnabled: c.backEnabled, inScroll: sv != nil, atTop: top)
        if mode == .back, let shelf = Self.horizontalShelf(at: start, in: host),
           PanelGestureRules.shelfKeepsSwipe(offsetX: shelf.contentOffset.x, insetLeft: shelf.adjustedContentInset.left) {
            mode = .none
        }
        scroll = sv
        return mode != .none
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handle(_ p: UIPanGestureRecognizer) {
        guard let c = config, let host else { return }
        let t = p.translation(in: host), v = p.velocity(in: host)
        switch p.state {
        case .began:
            if mode == .watch { c.onScroll?() }   // 手指落在列表上开滑 → 面板自动撑高一档
            if mode == .pull || mode == .back { grab() }
            base = .zero
            report(c, t)
        case .changed:
            if mode == .watch, let s = scroll,
               PanelGestureRules.shouldTakeOver(atTop: PanelGestureRules.atTop(offsetY: s.contentOffset.y, insetTop: s.adjustedContentInset.top), velocityY: v.y) {
                mode = .pull
                base = t
                grab()
            }
            if mode == .pull, let s = scroll { pinTop(s) }
            report(c, t)
        case .ended, .cancelled, .failed:
            let d = CGPoint(x: t.x - base.x, y: t.y - base.y)
            switch mode {
            case .pull: c.onPullEnd(PanelGestureRules.project(d.y, velocity: p.state == .ended ? v.y : 0))
            case .back: c.onBackEnd(PanelGestureRules.project(max(0, d.x), velocity: p.state == .ended ? v.x : 0))
            case .none, .watch: break
            }
            mode = .none
            scroll = nil
            base = .zero
        default:
            break
        }
    }

    private var base = CGPoint.zero

    /// 掐掉手指下列表自己的拖动（toggle isEnabled = 取消当前识别），拉面板时钉回顶部，免得列表和面板一起动。
    private func grab() {
        guard let s = scroll else { return }
        s.panGestureRecognizer.isEnabled = false
        s.panGestureRecognizer.isEnabled = true
        if mode == .pull { pinTop(s) }
    }

    private func pinTop(_ s: UIScrollView) {
        let top = -s.adjustedContentInset.top
        if s.contentOffset.y != top { s.setContentOffset(CGPoint(x: s.contentOffset.x, y: top), animated: false) }
    }

    private func report(_ c: PanelGestureProbe, _ t: CGPoint) {
        switch mode {
        case .pull: c.onPull(t.y - base.y)
        case .back: c.onBack(max(0, t.x - base.x))
        case .none, .watch: break
        }
    }

    /// 手指下的横向货架（从命中视图往上找第一个只横向滚的列表）。
    static func horizontalShelf(at point: CGPoint, in host: UIView) -> UIScrollView? {
        var v = host.hitTest(point, with: nil)
        while let cur = v, cur !== host {
            if let s = cur as? UIScrollView, s.isScrollEnabled,
               PanelGestureRules.isHorizontalOnly(content: s.contentSize, bounds: s.bounds.size) { return s }
            v = cur.superview
        }
        return nil
    }

    /// 手指下最近的竖向列表（从命中视图往上找，跳过横向货架）；命中链里找不到再按几何找最深的一个；都没有返回 nil。
    static func verticalScroll(at point: CGPoint, in host: UIView) -> UIScrollView? {
        func vertical(_ s: UIScrollView) -> Bool {
            s.isScrollEnabled && !PanelGestureRules.isHorizontalOnly(content: s.contentSize, bounds: s.bounds.size)
        }
        var v = host.hitTest(point, with: nil)
        while let cur = v, cur !== host {
            if let s = cur as? UIScrollView, vertical(s) { return s }
            v = cur.superview
        }
        var best: (UIScrollView, Int)?
        func walk(_ v: UIView, _ depth: Int) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            if let s = v as? UIScrollView, vertical(s), s.convert(s.bounds, to: host).contains(point), depth >= (best?.1 ?? -1) {
                best = (s, depth)
            }
            for sub in v.subviews { walk(sub, depth + 1) }
        }
        walk(host, 0)
        return best?.0
    }
}
