import SwiftUI

/// 折叠时的上半屏：专辑封面放大虚化铺底（颜色随封面），左封面右歌名，下面进度条。
struct TopPanel: View {
    @ObservedObject var player: SongPlayer

    var body: some View {
        GeometryReader { geo in
            ZStack {
                CoverBackdrop(url: player.cover)
                VStack(spacing: 0) {
                    header
                    Spacer()
                    progress.padding(.bottom, 72)
                }
                .padding(.top, 50)
                .padding(.horizontal, 24)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            coverImage.frame(width: 92, height: 92).clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(player.title).font(.custom(AppFonts.round, size: 28))
                Text(player.artist).font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
        }
    }

    private var coverImage: some View {
        Group {
            if let u = player.cover, let img = UIImage(contentsOfFile: u.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else { Color.gray }
        }
    }

    private var progress: some View {
        TimelineView(.periodic(from: .distantPast, by: 0.5)) { _ in
            let t = player.currentTime, d = player.duration
            VStack(spacing: 4) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(.white.opacity(0.85)).frame(width: g.size.width * CGFloat(t / max(d, 1)))
                    }
                }
                .frame(height: 3)
                HStack {
                    Text(fmt(t)); Spacer(); Text("-" + fmt(d - t))
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func fmt(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

private struct CoverBackdrop: View {
    let url: URL?
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let url, let img = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: geo.size.width * 1.3, height: geo.size.height * 1.3)
                        .blur(radius: 46)
                        .saturation(1.3)
                        .brightness(-0.18)
                }
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
    }
}
