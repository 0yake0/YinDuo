import CodaCore
import SwiftUI

// 进度条与封面缩略图（从 MusicDock.swift 拆出）

/// 底栏曲目区（歌名 / 进度条 / 歌手）的固定几何。
/// 歌名行和歌手行等高，进度条夹在正中 → 进度线中心 = 行中线 = 滚筒销钉中心（RollerHole.pinCenterY），
/// 不随歌名里的音质角标、取源转圈、中英文行高变化而上下跳。
enum DockTrackLayout {
    /// 歌名行 / 歌手行的固定高度（容得下 16pt 中文歌名的行高）。
    static let lineRow: CGFloat = 22
    static let spacing: CGFloat = 2
    /// 进度条布局高度；触控区再往上下各扩 3pt。
    static let scrubberHeight: CGFloat = 16
    static let touchOutset: CGFloat = 3
    /// 轨道粗细（已播部分同粗、圆头）、进度圆点、拖动时圆点、高光副歌小白点。
    static let track: CGFloat = 5
    static let knob: CGFloat = 11
    static let knobDragging: CGFloat = 16
    static let chorusDot: CGFloat = 7

    static var stackHeight: CGFloat { lineRow * 2 + spacing * 2 + scrubberHeight }
    /// 进度线中心在曲目行（高 rowHeight、竖直居中）里的 y。
    static func scrubberCenterY(rowHeight: CGFloat) -> CGFloat {
        (rowHeight - stackHeight) / 2 + lineRow + spacing + scrubberHeight / 2
    }
}

/// 可拖动的进度条（参考汽水）：粗线 + 当前进度圆点；小白点标出高光片段（副歌）起点，点一下跳过去。
struct Scrubber: View {
    @ObservedObject var player: SongPlayer
    @State private var dragFraction: CGFloat?
    /// 一次拖动开头判方向：横拖才算拖进度，竖拖留给外面「拉高胶囊」。
    @State private var horizontal: Bool?
    /// 自己的时钟：外层有暂停的 TimelineView 时，里面的 TimelineView 不走（转屏才刷新），改用 Timer 推重绘。
    @State private var tick = 0

    var body: some View {
        Group {
            GeometryReader { g in
                let w = g.size.width
                let _ = tick
                let live = CGFloat(min(1, max(0, player.currentTime / max(player.duration, 1))))
                let f = dragFraction ?? live
                let chorus = player.info?.chorusStart.map { CGFloat($0 / max(player.duration, 1)) }
                let L = DockTrackLayout.self
                let knob = dragFraction == nil ? L.knob : L.knobDragging
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2)).frame(height: L.track)
                    // 已播部分同粗；宽度至少一个轨道粗，圆头不被压扁
                    Capsule().fill(.white.opacity(0.85)).frame(width: max(L.track, w * f), height: L.track)
                    if let chorus, chorus > 0, chorus < 1 {
                        Circle().fill(.white).frame(width: L.chorusDot, height: L.chorusDot)
                            .overlay(Circle().stroke(.black.opacity(0.25), lineWidth: 0.5))
                            .offset(x: w * chorus - L.chorusDot / 2)
                    }
                    Circle().fill(.white).frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.35), radius: 2)
                        .offset(x: min(w - knob, max(0, w * f - knob / 2)))
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) {
                    if dragFraction != nil {
                        Text("\(Self.clock(Double(f) * player.duration)) / \(Self.clock(player.duration))")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                            .offset(y: -12)
                    }
                }
                .contentShape(Rectangle().inset(by: -DockTrackLayout.touchOutset))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let dx = abs(v.translation.width), dy = abs(v.translation.height)
                            if horizontal == nil, max(dx, dy) > 6 { horizontal = dx > dy }
                            if horizontal == true { dragFraction = min(1, max(0, v.location.x / w)) }
                        }
                        .onEnded { v in
                            let dx = abs(v.translation.width), dy = abs(v.translation.height)
                            if horizontal == true || max(dx, dy) <= 6 {
                                var x = min(1, max(0, v.location.x / w))
                                // 轻点到高光白点附近 = 跳到高光
                                if horizontal != true, let chorus, abs(x - chorus) * w < 12 { x = chorus }
                                player.seek(Double(x) * player.duration)
                            }
                            dragFraction = nil
                            horizontal = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragFraction == nil)
            }
        }
        .frame(height: DockTrackLayout.scrubberHeight)
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            if player.isPlaying || dragFraction != nil { tick &+= 1 }
        }
    }

    static func clock(_ t: Double) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct CoverThumb: View {
    let url: URL?
    var size: CGFloat = 44
    var round = false
    var cornerRadius: CGFloat? = nil
    var body: some View {
        Group {
            if let url, url.isFileURL, let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: {
                    LinearGradient(colors: [.teal.opacity(0.5), .indigo.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.7)))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(round ? AnyShape(Circle()) : AnyShape(DockShape(radius: cornerRadius ?? size * 0.18)))
    }
}

// MARK: - 面板
