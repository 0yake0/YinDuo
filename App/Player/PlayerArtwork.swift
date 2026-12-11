import SwiftUI

/// 播放页居中大封面 + 歌曲信息（歌名 / 歌手·来源 / 音质 chip）。
/// 左右滑切歌复用 App 内已有的 CoverFlowRules。
/// iOS 17 兼容：全部使用 iOS 17 及以下 API；语义字体自动支持 Dynamic Type；
/// Reduce Motion 时关闭位移与阴影动画；含可访问性标签。
struct PlayerArtwork: View {
    @ObservedObject var player: SongPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragDX: CGFloat = 0
    @GestureState private var dragging = false

    // 8pt 网格（HIG）：4/8/16/24
    private let spaceTight: CGFloat = 4
    private let spaceSmall: CGFloat = 8
    private let spaceGroup: CGFloat = 16
    private let cornerRadius: CGFloat = 22
    private let pitch: CGFloat = 80

    var body: some View {
        VStack(spacing: spaceGroup) {
            artwork
            info
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(player.title)，\(player.artist)")
    }

    // MARK: 封面

    private var artwork: some View {
        Group {
            if let cover = player.cover, let image = UIImage(contentsOfFile: cover.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(white: 0.43).opacity(0.35)
                    Image(systemName: "music.note").font(.largeTitle)
                }
            }
        }
        .frame(width: artworkSize, height: artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
        .offset(x: offsetX)
        .animation(
            reduceMotion ? nil : .interactiveSpring(response: 0.32, dampingFraction: 0.82),
            value: dragDX
        )
        .gesture(swipe)
    }

    private var artworkSize: CGFloat { min(UIScreen.main.bounds.width - 64, 380) }

    private var offsetX: CGFloat {
        CoverFlowRules.shift(
            dx: dragDX,
            pitch: pitch,
            hasPrev: player.queue.indices.contains(player.index - 1),
            hasNext: player.queue.indices.contains(player.index + 1)
        )
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { dragDX = $0.translation.width }
            .onEnded { value in
                let step = CoverFlowRules.commit(
                    dx: value.translation.width,
                    predicted: value.predictedEndTranslation.width,
                    pitch: pitch,
                    hasPrev: player.queue.indices.contains(player.index - 1),
                    hasNext: player.queue.indices.contains(player.index + 1)
                )
                if step > 0 { player.nextSong() }
                else if step < 0 { player.previousSong() }
                dragDX = 0
            }
    }

    // MARK: 歌曲信息

    private var info: some View {
        VStack(spacing: spaceSmall) {
            Text(player.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: spaceTight) {
                Text(player.artist)
                if !player.sourceName.isEmpty {
                    Circle().fill(Color(red: 0.925, green: 0.286, blue: 0.286)).frame(width: 6, height: 6)
                    Text(player.sourceName)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if !player.qualityLabel.isEmpty {
                Text(player.qualityLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, spaceSmall)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .multilineTextAlignment(.center)
    }
}
