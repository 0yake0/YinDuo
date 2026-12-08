import CoreGraphics

/// 常驻水底封面的落点规则（纯几何，不依赖 UI；scripts/test-cover-resident.sh 直接编这个文件做单测）。
/// 全部是屏幕坐标（点）。
struct CoverResidentLayout: Equatable {
    /// 封面落点
    var cover: CGRect
    /// 歌名字图落点（宽 = 可用宽，高 = 字图实际高）
    var caption: CGRect
    /// 封面在不在水底
    var shown: Bool
    /// 歌名在不在（盖板拉开时盖板上已有歌名 → 淡掉）
    var captionShown: Bool

    enum Align: String { case left, center }

    static let padX: CGFloat = 24
    /// 比盖板详情区那张封面放大这么多
    static let enlarge: CGFloat = 1.6
    static let maxSide: CGFloat = 270
    static let minSide: CGFloat = 96
    /// 封面和上面盖板下沿 / 歌名之间的空
    static let gap: CGFloat = 18
    static let captionGap: CGFloat = 12

    /// 歌名字图能用的宽度
    static func captionWidth(screenW: CGFloat) -> CGFloat { max(80, screenW - padX * 2) }

    /// - hasSong: 有当前歌（在放或暂停）且有封面
    /// - enabled: 设置 → 外观「水底封面」
    /// - fold: 半折叠（上半屏已有封面类样式 → 水底封面隐藏，避免两份）
    /// - lidOpen: 歌词盖板拉开（封面往下让到盖板下面，歌名淡掉）
    /// - detailSide: 盖板详情区原来那张封面的边长
    /// - peekBottom / openBottom: 盖板收起 / 拉开时的下沿
    /// - dockTop: 底栏收起时的上沿（封面和字都不能压上去）
    /// - captionH: 歌名字图高度（0 = 没字）
    static func make(hasSong: Bool, enabled: Bool, fold: Bool, lidOpen: Bool, screenW: CGFloat,
                     detailSide: CGFloat, peekBottom: CGFloat, openBottom: CGFloat, dockTop: CGFloat,
                     captionH: CGFloat, align: Align) -> CoverResidentLayout {
        let top = (lidOpen ? openBottom : peekBottom) + gap
        let capBlock = !lidOpen && captionH > 0 ? captionGap + captionH : 0
        let room = dockTop - gap - top - capBlock
        var side = min(maxSide, detailSide * enlarge, screenW - padX * 2)
        side = max(minSide, min(side, room))
        let x = align == .center ? (screenW - side) / 2 : padX
        let cover = CGRect(x: x, y: top, width: side, height: side)
        let cw = captionWidth(screenW: screenW)
        let caption = CGRect(x: padX, y: cover.maxY + captionGap, width: cw, height: captionH)
        let shown = enabled && hasSong && !fold
        return CoverResidentLayout(cover: cover, caption: caption, shown: shown,
                                   captionShown: shown && !lidOpen && captionH > 0)
    }

    /// 半折叠 + 封面流：当前歌的封面沉进下半屏水池（跟展开时一样，封面 + 歌名）。
    /// 浏览态也一直留在水底（不浮上来）；选中新歌掉下去以后换成新的那张（PondCover 现成的换歌动画）。
    /// - pond: 下半屏水池（屏幕坐标）
    static func foldPond(hasSong: Bool, enabled: Bool, pond: CGRect, dockTop: CGFloat,
                         captionH: CGFloat, align: Align) -> CoverResidentLayout {
        let top = pond.minY + gap
        let capBlock = captionH > 0 ? captionGap + captionH : 0
        let room = min(dockTop, pond.maxY) - gap - top - capBlock
        var side = min(maxSide, pond.width - padX * 2)
        side = max(minSide, min(side, room))
        let x = align == .center ? pond.minX + (pond.width - side) / 2 : pond.minX + padX
        let cover = CGRect(x: x, y: top, width: side, height: side)
        let caption = CGRect(x: pond.minX + padX, y: cover.maxY + captionGap,
                             width: max(80, pond.width - padX * 2), height: captionH)
        let shown = enabled && hasSong
        return CoverResidentLayout(cover: cover, caption: caption, shown: shown, captionShown: shown && captionH > 0)
    }
}
