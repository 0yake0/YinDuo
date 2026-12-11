import SwiftUI

/// 全屏播放页背景：黑色底 + 封面取色大模糊 + 顶部/底部渐变遮罩。
/// 遵循 Apple HIG：文字与背景对比度 ≥ 4.5:1；Reduce Motion 开启时不做呼吸缩放。
/// 复用 App 内已有的 CoverInk（封面取色），不依赖鱼池、不跨模块引用设计系统。
struct PlayerBackground: View {
    let player: SongPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let cover = player.cover, let ink = CoverInk.ink(for: cover) {
                Image(uiImage: ink.image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 48)
                    .saturation(0.9)
                    .opacity(0.45)
                    .scaleEffect(player.animating && !reduceMotion ? 1.06 : 1)
                    .animation(
                        player.animating && !reduceMotion
                            ? .easeInOut(duration: 6).repeatForever(autoreverses: true)
                            : nil,
                        value: player.animating
                    )
                    .ignoresSafeArea()
            }

            // 遮罩：顶部稍暗显控制条，底部压黑保证歌词/控件可读（对比度 HIG）
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.35), location: 0),
                    .init(color: .clear, location: 0.3),
                    .init(color: .clear, location: 0.55),
                    .init(color: .black.opacity(0.55), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
        .accessibilityHidden(true)
    }
}
