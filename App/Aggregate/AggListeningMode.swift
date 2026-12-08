import CodaCore
import PondKit
import SwiftUI

// 汽水听歌模式：
// - 今天页融合日推大卡下面一行横滑卡片（上游 ListeningModeCard：每个模式一套情绪配色 + 汽水图标）；
// - 点开 = 该模式汽水推荐流连续播放（SongPlayer.playFeed，播完自动续）；
// - 底栏歌名下显示当前模式名（AggListeningModeChip）；
// 汽水没登录时整行隐藏。数据走 YinDuoBridge/YDListeningMode.swift。

/// 今天页那一行听歌模式卡片。
struct AggListeningModeRow: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var modes = YDListeningModes.shared
    @ObservedObject private var qishui = YDQishui.shared
    @ObservedObject private var core = YDAggCore.shared

    var body: some View {
        if qishui.isLoggedIn, core.isActive("qishui") {   // 统一闸门
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(PlatformBrand.color("qishui")).frame(width: 8, height: 8)
                    Text("听歌模式").font(.system(size: 15, weight: .bold))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                    Spacer()
                    if modes.isLoading && !modes.modes.isEmpty { ProgressView().controlSize(.small) }
                }
                .padding(.top, 18).padding(.bottom, 10)
                content
            }
            .task { await modes.load() }
            .accessibilityIdentifier("aggListeningModes")
        }
    }

    private var subtitle: String {
        if let s = player.feedScene, s.id != YDQishui.defaultScene.id { return "正在听「\(s.title)」· 汽水连续推歌" }
        return modes.modes.isEmpty ? "汽水按情绪连续推歌" : "\(modes.modes.count) 种 · 汽水按情绪连续推歌"
    }

    @ViewBuilder private var content: some View {
        if modes.modes.isEmpty {
            if let error = modes.error {
                HStack(spacing: 10) {
                    Text(error).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                    Spacer(minLength: 6)
                    Button { Task { await modes.load(force: true) } } label: {
                        Text("重试").font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 14).frame(height: 30)
                            .liquidGlass(Capsule(), interactive: true, tint: .orange.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(0..<6, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: YDListeningModeStyle.cardCornerRadius, style: .continuous)
                                .fill(.white.opacity(0.07))
                                .frame(width: YDListeningModeStyle.cardSide, height: YDListeningModeStyle.cardSide)
                        }
                    }
                }
                .scrollIndicators(.hidden).disabled(true)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(modes.modes) { scene in
                            YDListeningModeCard(scene: scene, state: phase(of: scene)) { play(scene) }
                                .id(scene.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                // 正在听的模式滚进视野（从别处进来、或下次打开面板时一眼看到哪张在放）。
                .onAppear { if let id = AggListeningModeState.activeMode(player)?.id { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private func phase(of scene: YDScene) -> YDListeningModeCard.Phase {
        guard player.feedScene?.id == scene.id else { return .idle }
        if !player.hasQueue && player.loadingText != nil { return .loading }
        return .current(isPlaying: player.isPlaying)
    }

    private func play(_ scene: YDScene) {
        // 已经在这个模式里：再点只是收起面板继续听，不重新拉流。
        if player.feedScene?.id == scene.id, player.hasQueue {
            if !player.isPlaying { player.play() }
        } else {
            player.playFeed(scene)
        }
        played()
    }
}

// MARK: - 底栏模式名

/// 底栏歌名后的小胶囊：当前在听哪个听歌模式（模式主色点 + 名字）。不在模式里不显示。
struct AggListeningModeChip: View {
    @ObservedObject var player: SongPlayer

    var body: some View {
        if let scene = AggListeningModeState.activeMode(player) {
            HStack(spacing: 4) {
                Circle().fill(YDListeningModeStyle.main(scene.mode)).frame(width: 6, height: 6)
                Text(scene.title).font(.system(size: 9.5, weight: .bold)).lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(YDListeningModeStyle.main(scene.mode).opacity(0.35), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.6))
            .fixedSize()
            .accessibilityLabel("听歌模式 \(scene.title)")
        }
    }
}

// MARK: - 实测脚本（DEBUG）

// MARK: - 当前听歌模式

enum AggListeningModeState {
    /// 当前在放的听歌模式（默认推荐 = 融合推荐，不算模式）。
    @MainActor static func activeMode(_ player: SongPlayer) -> YDScene? {
        guard let s = player.feedScene, s.id != YDQishui.defaultScene.id else { return nil }
        return s
    }
}
