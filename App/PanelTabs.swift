import CodaCore
import SwiftUI

// 面板四个 Tab：今天 / 搜索 / 歌手 / 我的（从 MusicDock.swift 拆出）

struct TodayTab: View {
    @ObservedObject var player: SongPlayer
    let open: (PanelDetail) -> Void
    let played: () -> Void
    @State private var scenes: [YDScene] = []
    @State private var playlists: [YDPlaylist] = []
    @State private var charts: [YDPlaylist] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FusionHero(player: player, played: played).padding(.top, 4)
            if !scenes.isEmpty {
                SectionHeader(title: "场景")
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(scenes) { s in
                            Button { player.playFeed(s); played() } label: {
                                HStack(spacing: 6) {
                                    if player.sourceName == s.title { Image(systemName: "waveform").font(.caption) }
                                    Text(s.title).font(.system(size: 14, weight: .semibold))
                                }
                                .padding(.horizontal, 16).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true, tint: player.sourceName == s.title ? .cyan.opacity(0.35) : nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            }
            if player.hasQueue {
                SectionHeader(title: "接下来 · \(player.sourceName)")
                let upcoming = Array(player.queue.enumerated()).filter { $0.offset >= player.index }.prefix(8)
                ForEach(upcoming, id: \.element.id) { i, s in
                    Button { player.jump(to: i) } label: { SongRow(song: s, playing: i == player.index) }.buttonStyle(.plain).songRowMenu(s, player: player)
                }
            }
            if !playlists.isEmpty { cards("为你推荐的歌单", playlists) }
            if !charts.isEmpty { cards("榜单", charts) }
            if let error { Text(error).font(.footnote).foregroundStyle(.orange).padding(.top, 12) }
        }
        .task {
            guard YDAggCore.shared.isActive("qishui") else { return }   // 统一闸门
            async let s = try? YDQishui.shared.scenes()
            async let p = try? YDQishui.shared.recommendedPlaylists()
            async let c = try? YDQishui.shared.charts()
            scenes = (await s ?? []).filter { $0.id != YDQishui.defaultScene.id }
            playlists = await p ?? []
            charts = await c ?? []
            if scenes.isEmpty && playlists.isEmpty && charts.isEmpty { error = "推荐内容没拉到（网络或签名服务问题）" }
        }
    }

    private func cards(_ title: String, _ items: [YDPlaylist]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items) { p in
                        Button { open(.playlist(p)) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverThumb(url: p.coverURL, size: 112)
                                Text(p.name).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                                    .frame(width: 112, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// 「融合电台」大卡。
struct FusionHero: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    var body: some View {
        Button { player.playFeed(YDQishui.defaultScene); played() } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("融合电台").font(.system(size: 24, weight: .heavy))
                    Text("按你的口味一直放下去，播完自动续").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 8) {
                        ForEach(Platform.allCases, id: \.self) { p in
                            HStack(spacing: 3) {
                                Circle().fill(p.color).frame(width: 7, height: 7)
                                Text(p.name).font(.system(size: 11, weight: .medium))
                            }
                            .opacity(p.connected ? 1 : 0.35)
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer()
                Image(systemName: player.sourceName == YDQishui.defaultScene.title && player.isPlaying ? "waveform" : "play.fill")
                    .font(.system(size: 24, weight: .bold))
                    .frame(width: 62, height: 62)
                    .liquidGlass(Circle(), interactive: true, tint: .cyan.opacity(0.45))
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .liquidGlass(RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true, tint: .teal.opacity(0.18))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 搜索

struct SearchTab: View {
    @ObservedObject var player: SongPlayer
    let open: (PanelDetail) -> Void
    let played: () -> Void
    @AppStorage("lastSearch") private var keyword = ""
    @State private var songs: [YDSong] = []
    @State private var artists: [YDArtist] = []
    @State private var status = ""
    @State private var hot: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GlassField(text: $keyword, prompt: "搜歌名 / 歌手", onSubmit: search)
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 10) }
            if songs.isEmpty && artists.isEmpty && !hot.isEmpty {
                SectionHeader(title: "大家在搜")
                FlowChips(items: hot) { keyword = $0; search() }
            }
            if !artists.isEmpty {
                SectionHeader(title: "歌手")
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(artists.prefix(10)) { a in
                            Button { open(.artist(a)) } label: { ArtistBubble(artist: a) }.buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if !songs.isEmpty {
                SectionHeader(title: "歌曲", action: "全部播放") { player.playList(songs, start: 0, name: "搜索：\(keyword)"); played() }
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                    Button { player.playList(songs, start: i, name: "搜索：\(keyword)"); played() } label: {
                        SongRow(song: s, playing: player.current?.id == s.id)
                    }
                    .buttonStyle(.plain)
                    .songRowMenu(s, player: player)
                }
            }
        }
        .padding(.top, 4)
        .task { if YDAggCore.shared.isActive("qishui") { hot = (try? await YDQishui.shared.hotSearchWords()) ?? [] } }
    }

    private func search() {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        status = "搜索中…"
        Task {
            // 汽水 + 已登录的其他平台并发搜，按名次交错合并；某家失败不拖累别家。
            let qishuiOn = YDAggCore.shared.isActive("qishui")   // 统一闸门
            let others = YDPlatforms.providers.filter { YDAggCore.shared.isActive($0) }
            async let a = qishuiOn ? (try? YDQishui.shared.searchArtists(k, limit: 10)) : nil
            var lists: [[YDSong]] = [], failures: [String] = []
            await withTaskGroup(of: (Int, String, Result<[YDSong], Error>).self) { group in
                if qishuiOn { group.addTask { @MainActor in (0, "qishui", await platformResult { try await YDQishui.shared.search(k) }) } }
                for (n, p) in others.enumerated() {
                    group.addTask { @MainActor in (n + 1, p, await platformResult { try await YDPlatforms.shared.search(p, k) }) }
                }
                var got: [(Int, [YDSong])] = []
                for await (order, p, r) in group {
                    switch r {
                    case .success(let s): got.append((order, s))
                    case .failure: failures.append(PlatformBrand.name(p))
                    }
                }
                lists = got.sorted { $0.0 < $1.0 }.map(\.1)
            }
            songs = PlatformBrand.interleave(lists)
            artists = await a ?? []
            let failed = failures.isEmpty ? "" : "（\(failures.joined(separator: "、"))搜索失败）"
            status = songs.isEmpty ? (failures.isEmpty ? "没搜到" : "搜索失败\(failed)") : failed
        }
    }
}

struct GlassField: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(.white.opacity(0.45)))
                .submitLabel(.search).onSubmit(onSubmit)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5)) }
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .liquidGlass(Capsule(), interactive: true)
    }
}

struct FlowChips: View {
    let items: [String]
    let tap: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { w in
                Button { tap(w) } label: {
                    Text(w).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 12).frame(height: 32).frame(maxWidth: .infinity)
                        .liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ArtistBubble: View {
    let artist: YDArtist
    var body: some View {
        VStack(spacing: 6) {
            CoverThumb(url: artist.coverURL, size: 72, round: true)
            Text(artist.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).frame(width: 80)
        }
    }
}

// MARK: 歌手

struct ArtistTab: View {
    let open: (PanelDetail) -> Void
    @AppStorage("lastArtistSearch") private var keyword = ""
    @State private var artists: [YDArtist] = []
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GlassField(text: $keyword, prompt: "搜歌手，比如 周杰伦", onSubmit: search)
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 10) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 12)], spacing: 16) {
                ForEach(artists) { a in
                    Button { open(.artist(a)) } label: { ArtistBubble(artist: a) }.buttonStyle(.plain)
                }
            }
            .padding(.top, 16)
        }
        .padding(.top, 4)
        .task { if artists.isEmpty, !keyword.isEmpty { search() } }
    }

    private func search() {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        status = "搜索中…"
        Task {
            guard YDAggCore.shared.isActive("qishui") else { status = "汽水未登录"; return }
            do {
                artists = try await YDQishui.shared.searchArtists(k)
                status = artists.isEmpty ? "没搜到这位歌手" : ""
            } catch { status = "搜索失败：\(error.localizedDescription)" }
        }
    }
}

struct ArtistDetail: View {
    @ObservedObject var player: SongPlayer
    let artist: YDArtist
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: artist.coverURL, size: 92, round: true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(artist.name).font(.system(size: 24, weight: .heavy))
                    Button { player.playList(songs, start: 0, name: artist.name); played() } label: {
                        Label("只放 TA 的歌", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 16).frame(height: 38)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                    }
                    .buttonStyle(.plain).disabled(songs.isEmpty)
                }
            }
            .padding(.vertical, 8)
            SectionHeader(title: "热门歌曲")
            if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)) }
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                Button { player.playList(songs, start: i, name: artist.name); played() } label: {
                    SongRow(song: s, index: i, playing: player.current?.id == s.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(s, player: player)
            }
        }
        .task {
            guard YDAggCore.shared.isActive("qishui") else { status = "汽水未登录"; return }
            do { songs = try await YDQishui.shared.artist(artist.id).songs; status = songs.isEmpty ? "没有可播的歌" : "" }
            catch { status = "加载失败：\(error.localizedDescription)" }
        }
    }
}

struct PlaylistDetail: View {
    @ObservedObject var player: SongPlayer
    let playlist: YDPlaylist
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: playlist.coverURL, size: 100)
                VStack(alignment: .leading, spacing: 8) {
                    Text(playlist.name).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                    if !songs.isEmpty { Text("\(songs.count) 首").font(.caption).foregroundStyle(.white.opacity(0.6)) }
                    Button { player.playList(songs, start: 0, name: playlist.name); played() } label: {
                        Label("全部播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 16).frame(height: 38)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                    }
                    .buttonStyle(.plain).disabled(songs.isEmpty)
                }
            }
            .padding(.vertical, 8)
            if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 12) }
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                Button { player.playList(songs, start: i, name: playlist.name); played() } label: {
                    SongRow(song: s, index: i, playing: player.current?.id == s.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(s, player: player)
            }
        }
        .task {
            guard YDAggCore.shared.isActive("qishui") else { status = "汽水未登录"; return }
            do { songs = try await YDQishui.shared.playlistSongs(playlist); status = songs.isEmpty ? "这个歌单是空的" : "" }
            catch { status = "加载失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: 我的

struct MineTab: View {
    @ObservedObject var player: SongPlayer
    let open: (PanelDetail) -> Void
    let played: () -> Void
    let onPalette: () -> Void
    @ObservedObject private var qishui = YDQishui.shared
    @ObservedObject private var platforms = YDPlatforms.shared
    @State private var loginOpen: Platform? = ProcessInfo.processInfo.environment["YD_LOGIN"].flatMap(Platform.init(rawValue:))
    @State private var playlists: [YDPlaylist] = []
    @State private var recent: [YDSong] = []
    /// 音乐平台列表默认折叠，只露一行「已登录几家」；YD_LOGIN 调试时自动展开。
    @AppStorage("platformsOpen") private var platformsOpen = ProcessInfo.processInfo.environment["YD_LOGIN"] != nil

    /// 折叠时的摘要行：五家色点（已登录的亮）+ 已登录家数 + 展开箭头。
    private var loggedIn: [Platform] {
        Platform.allCases.filter { p in p == .qishui ? qishui.isLoggedIn : platforms.nicknames[p.rawValue] != nil }
    }
    /// 一家都没登录时强制展开，否则找不到登录入口。
    private var listShown: Bool { platformsOpen || loggedIn.isEmpty }

    private var platformsHeader: some View {
        let on = loggedIn
        return Button {
            withAnimation(.snappy) { platformsOpen.toggle(); if !platformsOpen { loginOpen = nil } }
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    ForEach(Platform.allCases, id: \.self) { p in
                        Circle().fill(p.color).frame(width: 9, height: 9).opacity(on.contains(p) ? 1 : 0.25)
                    }
                }
                Text(on.isEmpty ? "还没登录平台" : "已登录 \(on.count) / \(Platform.allCases.count) 家")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(on.map(\.name).joined(separator: "、")).font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .rotationEffect(.degrees(listShown ? 180 : 0))
            }
            .padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "音乐平台")
            VStack(spacing: 0) {
                platformsHeader
                Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                LanLoginEntryRow()
                if listShown {
                Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                ForEach(Platform.allCases, id: \.self) { p in
                    HStack(spacing: 12) {
                        Circle().fill(p.color).frame(width: 10, height: 10)
                        Text(p.name + "音乐").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        if p == .qishui && qishui.isLoggedIn {
                            Text(qishui.nickname).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                            Menu { Button("退出登录", role: .destructive) { Task { try? await YDAggCore.shared.signOutAndPurge("qishui") } } } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(.white.opacity(0.7))
                            }
                        } else if p == .qishui {
                            Button(loginOpen == p ? "收起" : "登录") { withAnimation(.snappy) { loginOpen = loginOpen == p ? nil : p } }
                                .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(p.color)
                        } else if let name = platforms.nicknames[p.rawValue] {
                            Text(name).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            Menu { Button("退出登录", role: .destructive) { Task { try? await YDAggCore.shared.signOutAndPurge(p.rawValue) } } } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(.white.opacity(0.7))
                            }
                        } else {
                            Button(loginOpen == p ? "收起" : "扫码登录") { withAnimation(.snappy) { loginOpen = loginOpen == p ? nil : p } }
                                .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(p.color)
                        }
                    }
                    .padding(.horizontal, 16).frame(height: 48)
                    if loginOpen == p && !p.connected {
                        Group {
                            if p == .qishui { QRLoginPane().colorScheme(.dark) } else if p == .qq { QQLoginPane() } else { PlatformQRPane(platform: p) }
                        }
                        .padding(.bottom, 14).transition(.opacity)
                    }
                    if p != Platform.allCases.last { Divider().overlay(.white.opacity(0.1)).padding(.leading, 38) }
                }
                }
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            SectionHeader(title: "外观")
            Button(action: onPalette) {
                HStack(spacing: 12) {
                    Image(systemName: "paintpalette.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.cyan)
                    Text("鱼池与歌词样式").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 16).frame(height: 48)
                .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
            }
            .buttonStyle(.plain)
            if qishui.isLoggedIn {
                if !playlists.isEmpty {
                    SectionHeader(title: "我的歌单")
                    ForEach(playlists) { p in
                        Button { open(.playlist(p)) } label: {
                            HStack(spacing: 12) {
                                CoverThumb(url: p.coverURL, size: 46)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                    if p.trackCount > 0 { Text("\(p.trackCount) 首").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)) }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.4))
                            }
                            .padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !recent.isEmpty {
                    SectionHeader(title: "最近播放", action: "全部播放") { player.playList(recent, start: 0, name: "最近播放"); played() }
                    ForEach(Array(recent.prefix(20).enumerated()), id: \.element.id) { i, s in
                        Button { player.playList(recent, start: i, name: "最近播放"); played() } label: {
                            SongRow(song: s, playing: player.current?.id == s.id)
                        }
                        .buttonStyle(.plain)
                        .songRowMenu(s, player: player)
                    }
                }
            }
        }
        .task(id: qishui.isLoggedIn) {
            guard qishui.isLoggedIn, YDAggCore.shared.isActive("qishui") else { playlists = []; recent = []; return }   // 统一闸门 + 退出清列表
            async let p = try? YDQishui.shared.myPlaylists()
            async let r = try? YDQishui.shared.recentSongs()
            playlists = await p ?? []
            recent = await r ?? []
        }
    }
}

/// 网易云 / QQ / 酷狗 / 波点 扫码登录（同汽水 QRLoginPane 的形状；出码 + 轮询全走核心桥接 YDPlatforms）。
struct PlatformQRPane: View {
    let platform: Platform
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var refresh = UUID()
    @State private var saved = false

    var body: some View {
        VStack(spacing: 12) {
            Text("用已登录的\(PlatformBrand.name(platform.rawValue)) App 扫码并确认").font(.footnote).foregroundStyle(.white.opacity(0.7))
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.white)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(10)
                } else { ProgressView().tint(.black) }
            }
            .frame(width: 180, height: 180)
            Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("刷新二维码") { refresh = UUID() }
                Button(saved ? "已存到相册" : "存到相册") {
                    if let image { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil); saved = true }
                }
                .disabled(image == nil)
            }
            .buttonStyle(.bordered).font(.system(size: 13))
        }
        .frame(maxWidth: .infinity)
        .task(id: refresh) { await run() }
        .onDisappear { YDPlatforms.shared.cancelLogin() }
    }

    private func run() async {
        image = nil; saved = false; status = "正在获取二维码…"
        do {
            let qr = try await YDPlatforms.shared.startQRLogin(platform.rawValue)
            image = qr.image.flatMap(UIImage.init(data:)) ?? qr.payload.flatMap(QRLoginPane.qrImage)
            status = "等待扫码"
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2.5))
                switch try await YDPlatforms.shared.pollQRLogin(qr) {
                case .waiting: status = "等待扫码"
                case .scanned: status = "已扫码，请在手机上点确认"
                case .processing: status = "正在完成登录…"
                case .expired: status = "二维码过期了，点「刷新二维码」"; return
                case .loggedIn(let name): status = "登录成功：\(name)"; return
                }
            }
        } catch is CancellationError {
        } catch { status = "失败：\(error.localizedDescription)" }
    }
}

/// QQ 音乐登录：QQ / 微信 / QQ 音乐 App 三种扫码 + 手机号。全走桥接 YDQQLogin（上游 QQMusicAuth / QQMusicAdditionalLogin）。
/// 只有点「刷新二维码」或换渠道才重新出码；切去别的 App 回来、或这块收起再展开，都接着等同一张码。
struct QQLoginPane: View {
    /// YD_QQ_CHANNEL=qq|wechat|qqmusic|phone 调试时直接选中渠道。
    @State private var channel = YDQQChannel(rawValue: ProcessInfo.processInfo.environment["YD_QQ_CHANNEL"] ?? "") ?? .qq
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var failed = false
    @State private var refresh = UUID()
    /// 只有显式刷新 / 换渠道才为 true；首次展开时若桥接层还挂着同渠道没过期的码，就接着等它。
    @State private var fresh = false
    @State private var saved = false

    var body: some View {
        VStack(spacing: 12) {
            Picker("登录方式", selection: $channel) {
                ForEach(YDQQChannel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).padding(.horizontal, 16)
            if channel == .phone {
                PhoneCodeLoginForm(hint: "用 QQ 音乐账号绑定的手机号登录（平台要求人机验证时请改用扫码）",
                                   send: { try await YDQQLogin.shared.sendPhoneCode(phone: $0) },
                                   login: { try await YDQQLogin.shared.phoneLogin(phone: $0, code: $1) })
                    .padding(.horizontal, 16)
            } else {
                Text(channel.scanHint).font(.footnote).foregroundStyle(.white.opacity(0.7))
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(.white)
                    if let image {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(10)
                    } else { ProgressView().tint(.black) }
                }
                .frame(width: 180, height: 180)
                Text(status).font(.footnote).foregroundStyle(failed ? Color.red : .white.opacity(0.6)).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("刷新二维码") { newCode() }
                    Button(saved ? "已存到相册" : "存到相册") {
                        if let image { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil); saved = true }
                    }
                    .disabled(image == nil)
                }
                .buttonStyle(.bordered).font(.system(size: 13))
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: refresh) { await run() }
        .onChange(of: channel) { _, _ in newCode() }
    }

    private func newCode() {
        fresh = true
        refresh = UUID()
    }

    private func run() async {
        guard channel != .phone else { YDQQLogin.shared.cancel(); return }
        let resume = !fresh && YDQQLogin.shared.canResume(channel)
        if !resume { image = nil; saved = false; status = "正在获取二维码…" }
        failed = false
        do {
            let name = try await YDQQLogin.shared.scanLogin(channel, fresh: !resume, onImage: { data in
                image = UIImage(data: data) ?? image
            }, onStatus: { status = $0 })
            status = "登录成功：\(name)"
        } catch is CancellationError {
        } catch {
            if Task.isCancelled { return }
            failed = true
            status = PhoneCodeLoginForm.describe(error)
        }
        fresh = false
    }
}

/// async 版 Result 包装（某家搜索失败不拖累别家）。
@MainActor
func platformResult<T>(_ body: @MainActor () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}
