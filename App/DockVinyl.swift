import CodaCore
import SwiftUI

// 黑胶碟与唱臂（从 MusicDock.swift 拆出）

/// 黑胶碟：封面做中心贴标，播放时旋转；右上角唱臂，播放落到碟上，暂停抬开。
struct VinylDisc: View {
    let url: URL?
    let size: CGFloat
    let playing: Bool
    @State private var base: Double = 0
    @State private var since: Date?
    /// 一圈秒数（真黑胶 1.8 秒太快，看着晕）。
    private let period: Double = 9

    var body: some View {
        // 9 秒一圈，30 帧足够顺；不限的话 ProMotion 会把整屏拉到 120Hz
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !playing)) { ctx in
            let t = base + (since.map { ctx.date.timeIntervalSince($0) } ?? 0)
            disc.rotationEffect(.degrees(t / period * 360))
        }
        .frame(width: size, height: size)
        .overlay { Tonearm(size: size).rotationEffect(.degrees(playing ? 17 : -8), anchor: UnitPoint(x: 0.9, y: 0.06)) }
        .animation(.spring(response: 0.7, dampingFraction: 0.75), value: playing)
        .onAppear { if playing { since = .now } }
        .onChange(of: playing) { _, now in
            if now { since = .now } else if let s = since { base += Date.now.timeIntervalSince(s); since = nil }
        }
    }

    private var disc: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.16), Color(white: 0.05), Color(white: 0.11), Color(white: 0.03)],
                                         center: .center, startRadius: size * 0.2, endRadius: size * 0.5))
            ForEach(0..<5) { i in
                Circle().stroke(.white.opacity(0.07), lineWidth: 0.5).padding(size * (0.05 + CGFloat(i) * 0.04))
            }
            // 斜向高光，转起来像唱片的反光
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.13), .clear, .clear, .white.opacity(0.09), .clear], center: .center))
            CoverThumb(url: url, size: size * 0.58, round: true)
            Circle().fill(.black.opacity(0.85)).frame(width: size * 0.06)
            Circle().stroke(.white.opacity(0.18), lineWidth: 0.8)
        }
    }
}

/// 唱臂：支点在碟的右上角，臂向下伸，末端唱头。
struct Tonearm: View {
    let size: CGFloat
    var body: some View {
        let pivot = CGPoint(x: size * 0.9, y: size * 0.06)
        let len = size * 0.6
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: pivot)
                p.addLine(to: CGPoint(x: pivot.x, y: pivot.y + len * 0.78))
                p.addLine(to: CGPoint(x: pivot.x - len * 0.09, y: pivot.y + len))
            }
            .stroke(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.6)], startPoint: .top, endPoint: .bottom),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(white: 0.85))
                .frame(width: size * 0.07, height: size * 0.13)
                .rotationEffect(.degrees(28))
                .position(x: pivot.x - len * 0.1, y: pivot.y + len)
            Circle().fill(RadialGradient(colors: [Color(white: 0.95), Color(white: 0.45)], center: .topLeading, startRadius: 0, endRadius: size * 0.1))
                .frame(width: size * 0.15, height: size * 0.15)
                .position(pivot)
                .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}
