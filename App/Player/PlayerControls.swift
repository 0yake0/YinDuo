import SwiftUI

/// 播放控制区：进度条 + 时间 + 标准传输控制 + 底部工具栏。
/// 遵循 Apple HIG：SF Symbols、触控目标 ≥44pt、语义字号（Dynamic Type）、
/// Reduce Motion、可访问性标签。iOS 17 兼容：无跨模块设计系统依赖，全部自包含。
struct PlayerControls: View {
    @ObservedObject var player: SongPlayer
    var onLyrics: () -> Void = {}
    var onQueue: () -> Void = {}
    var onMore: () -> Void = {}

    @State private var scrub: Double = 0
    @State private var scrubbing = false

    private let controlSize: CGFloat = 44
    private let spaceGroup: CGFloat = 24
    private let spaceTight: CGFloat = 4

    var body: some View {
        VStack(spacing: 16) {
            progress
            transport
            utility
        }
        .onChange(of: player.currentTime) { _, new in
            if !scrubbing { scrub = new }
        }
    }

    // MARK: 进度条

    private var progress: some View {
        VStack(spacing: spaceTight) {
            Slider(value: $scrub, in: 0...max(player.duration, 1), step: 1) { editing in
                scrubbing = editing
                if !editing { player.seek(scrub) }
            }
            .tint(.primary)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(format(scrub)) / \(format(player.duration))")

            HStack {
                Text(format(scrub)).font(.footnote)
                Spacer()
                Text(format(player.duration)).font(.footnote)
            }
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    // MARK: 传输控制

    private var transport: some View {
        HStack(spacing: spaceGroup) {
            transportButton(
                systemImage: player.liked ? "heart.fill" : "heart",
                label: player.liked ? "取消喜欢" : "喜欢",
                size: controlSize
            ) { player.toggleLike() }

            transportButton(systemImage: "backward.fill", label: "上一首", size: controlSize) {
                player.previousSong()
            }

            transportButton(
                systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                label: player.isPlaying ? "暂停" : "播放",
                size: 64,
                pointSize: 34
            ) { player.toggle() }

            transportButton(systemImage: "forward.fill", label: "下一首", size: controlSize) {
                player.nextSong()
            }

            transportButton(systemImage: "quote.bubble", label: "歌词", size: controlSize, action: onLyrics)
        }
        .foregroundStyle(.primary)
    }

    // MARK: 底部工具栏

    private var utility: some View {
        HStack(spacing: spaceGroup) {
            utilityButton("list.bullet", label: "播放队列", action: onQueue)
            Spacer()
            Text("音多").font(.caption2).foregroundStyle(.secondary)
            Spacer()
            utilityButton("ellipsis.circle", label: "更多", action: onMore)
        }
        .foregroundStyle(.primary)
    }

    // MARK: 复用按钮构造（>=44pt 命中区 + Reduce Motion 缩放）

    @ViewBuilder
    private func transportButton(
        systemImage: String,
        label: String,
        size: CGFloat,
        pointSize: CGFloat? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(pointSize.map { .system(size: $0) } ?? (size > controlSize ? .title2 : .title3))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(ReducedMotionPressStyle(diameter: size))
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func utilityButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body)
                .frame(width: controlSize, height: controlSize)
                .contentShape(Circle())
        }
        .buttonStyle(ReducedMotionPressStyle(diameter: controlSize))
        .accessibilityLabel(label)
    }

    private func format(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }
}

/// 本地 ButtonStyle：命中区 ≥44pt；Reduce Motion 开启时关闭按压缩放（HIG）。
/// 自包含，不依赖 CodaCore 的 internal 类型。iOS 17 兼容。
private struct ReducedMotionPressStyle: ButtonStyle {
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
