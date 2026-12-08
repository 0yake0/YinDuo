import PondKit
import SwiftUI

/// 听歌模式：不看鱼池（省电）。鱼池整块停掉（和睡眠全黑同一个开关：GPU 一帧不画），
/// 展开时主盖板直接按半折叠上半屏摆、高度铺满整屏（YinDuoApp 里 foldH = 屏高），字不掉水。
/// 半折叠时不进听歌模式（鱼池照常），展开回来自动接着生效。点底栏黑胶切换。
enum ListenMode {
    static let key = "listenMode"

    @MainActor static func apply(_ on: Bool, controller: PondController) {
        if controller.blackout != on { controller.blackout = on }
    }
}
