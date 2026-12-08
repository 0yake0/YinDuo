// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: public surface over Coda's Cover Flow layout (CoverFlowView.swift /
// CoverFlowFlip.swift). Upstream files stay untouched; 音多 半折叠上半屏「封面流」用它排封面。
import CoreGraphics
import QuartzCore

/// 上游封面流的 3D 透视排布：中间那张正对，两侧斜着叠在一起。
/// `distance` = 这张封面离正中间差几首（可以是小数，拖动中途连续插值）。
public struct YDCoverFlowGeometry: Equatable, Sendable {
    private let base: CoverFlowGeometry

    public init(size: CGSize) { base = CoverFlowGeometry(size: size) }

    /// 封面边长（点）
    public var side: CGFloat { base.side }
    /// 正中间那张的中心
    public var center: CGPoint { base.center }
    /// 每边画几张看得见
    public var reach: Int { base.reach }
    /// 手指走多远 = 挪一张
    public var dragStep: CGFloat { base.dragStep }
    /// 上游倒影高度占封面边长的比例
    public static var reflectionRatio: CGFloat { CoverFlowGeometry.reflectionRatio }

    /// 横向位置（相对中心）
    public func x(_ distance: CGFloat) -> CGFloat { base.x(distance) }
    /// 越远越暗：盖一层多少不透明度的底色
    public func dimming(_ distance: CGFloat) -> Double { base.dimming(distance) }
    /// 中间那张翻面时，两边邻居被推开多少
    public func spread(_ distance: CGFloat, flip: CGFloat) -> CGFloat { base.spread(distance, flip: flip) }
    /// 绕封面自身中心的转动；flip ±1 = 侧立，±2 = 背面
    public func pose(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D { base.pose(distance, flip: flip) }
    /// 同一个转动，给左上角为原点画的视图用（SwiftUI projectionEffect）
    public func transform(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D {
        let toOrigin = CATransform3DMakeTranslation(-side / 2, -side / 2, 0)
        let back = CATransform3DMakeTranslation(side / 2, side / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, base.pose(distance, flip: flip)), back)
    }

    /// 上游翻面的时长与缓动（一离开就快、落定慢，侧立时不停顿）
    public static var flipDuration: Double { CoverFlowFlip.Timing.flip }
    @MainActor public static func flipEased(_ t: CGFloat) -> CGFloat { CoverFlowFlip.eased(t) }
}

// 截图 / 自检用：App 侧拼一条本地封面的演示队列（不走任何平台）。
extension YDSong {
    public static func demo(index: Int, title: String, artist: String, album: String, cover: URL?) -> YDSong {
        YDSong(id: "demo:\(index)", provider: "demo", trackID: String(index), title: title, artist: artist,
               album: album, coverURL: cover, duration: 40)
    }
}
