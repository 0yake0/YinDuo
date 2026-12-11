import CodaCore
import PondKit
import SwiftUI
import UIKit

// MARK: - 方案二：歌词沉浸播放页（去鱼池）
// 独立文件，不改动原鱼池视图树。App 入口一行切到 ImmersiveRoot 即可。
// 只依赖现有模块：SongPlayer / KaraokeText / Scrubber / CoverThumb / CoverInk / MusicDock。
// 全部 API ≤ iOS 17，无 iOS 26 液态玻璃硬依赖（liquidGlass 内有 #available 回退）。

/// 全屏根视图：沉浸播放页 + 保留原底栏（今天/搜索/歌手/我的/设置）与所有宿主能力。
struct ImmersiveRoot: View {
    // 保留引擎：SleepMode.attach / MusicDock / CoverSink / PondPickerForm 仍依赖 controller，
    // 但本页不渲染 PondView —— 视觉上完全没有鱼池。
    @State private var controller = PondController(theme: "pebbles")
    @StateObject private var player = SongPlayer()
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("lyricFont") private var lyricFont = AppFonts.brush
    @AppStorage("lyricMode2") private var lyricMode: LyricMode = .karaoke
    @AppStorage("lyricTemplate") private var lyricTemplate = "karaoke"
    @AppStorage("lyricBacking") private var backing: LyricBacking = .mist
    @State private var sleep = SleepMode()

    var body: some View {
        GeometryReader { geo in
            let layout = StageLayout(geo)
            ZStack {
                ImmersiveBackground(player: player)

                ImmersivePlayerView(player: player, font: lyricFont, size: geo.size)
                    .environment(\.lyricInk, CoverInk.ink(for: player.cover))

                if !sleep.active {
                    MusicDock(
                        player: player,
                        area: CGRect(origin: .zero, size: geo.size),
                        size: geo.size,
                        appearance: {
                            AnyView(PondPickerForm(
                                controller: controller,
                                lyricFont: $lyricFont,
                                lyricMode: $lyricMode,
                                backing: $backing,
                                lyricTemplate: $lyricTemplate,
                                embedded: true,
                                player: player
                            ))
                        },
                        onSleep: { withAnimation(.easeInOut(duration: 0.8)) { sleep.enter() } }
                    )
                }

                if sleep.active {
                    SleepOverlay(sleep: sleep, player: player, layout: layout, size: geo.size)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
        }
        .modifier(QishuiVerificationSheet())
        .modifier(LanLoginHost())
        .modifier(SettingsFeedbackHost())
        .modifier(YinDuoServicesHost())
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = SleepClock.keepScreenAwake(foreground: true)
            controller.onEvent = { e in MainActor.assumeIsolated { PondSFX.shared.handle(e) } }
            _ = PondSFX.shared
            player.startFusionIfIdle()
            sleep.attach(player: player, controller: controller)
            if ProcessInfo.processInfo.environment["SLEEP_MODE"] == "1" { sleep.enter() }
        }
        .onReceive(YDQishui.shared.$isLoggedIn) { if $0 { player.startFusionIfIdle() } }
        .onChange(of: scenePhase) { _, ph in
            let on = ph != .background
            if ph == .active || ph == .background {
                UIApplication.shared.isIdleTimerDisabled = SleepClock.keepScreenAwake(foreground: ph == .active)
            }
            controller.suspended = !on
            player.onScreen = on
            if ph == .active { YDDownload.shared.resumeAfterForeground() }
        }
    }
}

/// 封面取色渐变背景：主色在上、环境光在中、黑色收底，保证文字对比度。
private struct ImmersiveBackground: View {
    @ObservedObject var player: SongPlayer

    var body: some View {
        let ink = CoverInk.ink(for: player.cover)
        ZStack {
            LinearGradient(
                colors: [
                    Color(ink?.main ?? UIColor.white).opacity(0.38),
                    Color(ink?.glow ?? UIColor.gray).opacity(0.20),
                    Color.black,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            Color.black.opacity(0.22)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: player.cover)
    }
}

/// 歌词沉浸主体：顶部信息条 → 歌曲头 → 大歌词区 → 进度 → 控制。
private struct ImmersivePlayerView: View {
    @ObservedObject var player: SongPlayer
    let font: String
    let size: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var artSize: CGFloat = 64
    @ScaledMetric(relativeTo: .largeTitle) private var lyricSize: CGFloat = 30
    @AppStorage("lyricTrans") private var showTrans = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            songHeader
            lyricsZone
            progressZone
            controls
        }
        .padding(.horizontal, 20)          // 8pt 网格
        .padding(.bottom, 96)              // 让出底栏胶囊（82pt）与圆角安全区
        .frame(width: size.width, height: size.height)
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.down")
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .accessibilityLabel("收起")
            Spacer()
            Text("正在播放")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.72))
            Spacer()
            Image(systemName: "ellipsis")
                .font(.title3)
                .frame(width: 44, height: 44)
                .accessibilityLabel("更多")
        }
        .padding(.top, 8)
    }

    private var songHeader: some View {
        HStack(spacing: 12) {
            CoverThumb(url: player.cover, size: artSize, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(player.title)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(player.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                if !player.qualityLabel.isEmpty {
                    Text(player.qualityLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.yellow.opacity(0.92))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(player.title)，\(player.artist)")
    }

    /// 主视觉：当前行逐字高亮（复用 KaraokeText 的封面取色 + 辉光），上下行渐隐预告。
    private var lyricsZone: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.animating)) { _ in
            let t = player.currentTime
            let lines = player.lines
            let idx = Self.currentIndex(lines, t)
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                if lines.isEmpty {
                    Text("暂无歌词")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.45))
                } else {
                    if let p = idx, p > 0 {
                        Text(lines[p - 1].text)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.32))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    if let i = idx {
                        VStack(spacing: 8) {
                            KaraokeText(
                                text: lines[i].text,
                                font: font,
                                size: lyricSize,
                                progress: Self.singProgress(lines, i, t)
                            )
                            .id(lines[i].id)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                                        removal: .opacity.combined(with: .move(edge: .top))
                                    )
                            )
                            if showTrans, let tr = lines[i].translation {
                                Text(tr)
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(1)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: lines[i].id)
                    }
                    if let i = idx, i + 1 < lines.count {
                        Text(lines[i + 1].text)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.30))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain)
    }

    private var progressZone: some View {
        VStack(spacing: 6) {
            HStack {
                Text(Scrubber.clock(player.currentTime))
                Spacer()
                Text(Scrubber.clock(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.72))
            Scrubber(player: player)
        }
        .padding(.vertical, 8)
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: 8) {
            Button { player.toggleLike() } label: {
                Image(systemName: player.liked ? "heart.fill" : "heart").font(.title2)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel(player.liked ? "取消收藏" : "收藏")

            Spacer(minLength: 0)

            Button { player.previousSong() } label: {
                Image(systemName: "backward.fill").font(.title2)
            }
            .frame(width: 52, height: 52)
            .accessibilityLabel("上一首")

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 68, height: 68)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .frame(width: 72, height: 72)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Button { player.nextSong() } label: {
                Image(systemName: "forward.fill").font(.title2)
            }
            .frame(width: 52, height: 52)
            .accessibilityLabel("下一首")

            Spacer(minLength: 0)

            Image(systemName: "list.bullet")
                .font(.title2)
                .frame(width: 44, height: 44)
                .accessibilityLabel("播放队列")
        }
        .buttonStyle(.plain)
    }

    // 与 LineLyrics 一致的换句/进度规则（私有函数在本模块内重新实现）
    private static func currentIndex(_ lines: [LyricLine], _ t: Double) -> Int? {
        lines.lastIndex(where: { $0.start - 0.25 <= t })
    }

    private static func singProgress(_ lines: [LyricLine], _ i: Int, _ t: Double) -> Double {
        let l = lines[i]
        if !l.words.isEmpty { return l.progress(at: t) }
        let next = i + 1 < lines.count ? lines[i + 1].start : l.end + 2
        let dur = max(0.6, (next - l.start) - 0.3)
        return min(max((t - l.start) / dur, 0), 1)
    }
}
