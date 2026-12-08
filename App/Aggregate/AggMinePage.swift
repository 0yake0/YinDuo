import CodaCore
import SwiftUI

// 我的页（聚合②）。
// 顶部：平台账号行（折叠一行：五色点 + 已登录 N/5 家）；展开后每家可登录 / 开关 / 按住 ≡ 拖动排序，
// 「排序」按钮弹 AggPlatformOrder（列表拖动）。顺序走 YDAggCore → AggregateMode.order。
// 下面按平台顺序一家一个可折叠分区（色点 + 昵称）：我喜欢的音乐 + 创建的歌单 + 收藏的歌单，点进去能播。
// 「最近播放」单独一节不分平台；「收藏专辑 / 关注歌手」多家合并成一节。数据全走门面 YDAggMine。

struct AggMinePage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var mine = YDAggMine.shared
    @State private var detail: YDAggMineList?
    @State private var showOrder = AggDebug.screen == "order"
    /// YD_LOGIN=qishui|qq|… 调试时直接展开该平台的登录块（配 YD_AGG=accounts）。
    @State private var loginOpen: String? = ProcessInfo.processInfo.environment["YD_LOGIN"]
    @State private var collectionTab = 0
    @State private var showAllCollections = false
    /// 账号行每次进「我的」都默认折叠成一行（不记忆上次展开）；一家都没登录时强制展开；YD_AGG=accounts 调试时展开。
    @State private var accountsOpen = AggDebug.screen == "accounts"
    /// 折叠了的平台分区（逗号分隔），默认全展开。
    @AppStorage("aggMineFolded") private var foldedRaw = ""
    /// 「最近播放」一节是否展开：每次进「我的」都默认折叠，不记忆。
    @State private var recentOpen = false
    @Environment(\.panelColumns) private var columns

    var body: some View {
        VStack(spacing: 0) {
            if let detail {
                AggBackBar(title: detail.name) { self.detail = nil }
                ScrollView {
                    AggMineListDetail(player: player, list: detail, played: played)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
            } else {
                ScrollView {
                    // 内屏竖屏两列：左 = 账号 / 最近播放 / 收藏，右 = 各家歌单分区；一列时照原顺序
                    if columns >= 2 {
                        PanelColumns {
                            accounts
                            if core.platforms.isEmpty { AggLoginHint { withAnimation(.snappy) { accountsOpen = true } } }
                            recentSection
                            collectionsSection
                        } right: {
                            LazyVStack(alignment: .leading, spacing: 0) { ForEach(mine.sections) { platformSection($0) } }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 12)
                    } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        accounts
                        if core.platforms.isEmpty {
                            AggLoginHint { withAnimation(.snappy) { accountsOpen = true } }
                        } else {
                            ForEach(mine.sections) { platformSection($0) }
                        }
                        recentSection
                        collectionsSection
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                }
                .refreshable { await mine.refresh(force: true) }
            }
        }
        .animation(.snappy, value: detail)
        .task(id: core.platforms) { await mine.refresh() }
        // 开着的歌单属于刚退出 / 关掉的平台：收起回列表（收藏专辑 / 歌手跨平台，不收）
        .onChange(of: core.platforms) { _, ps in
            if let d = detail, d.kind != .album, d.kind != .artist, !ps.contains(d.platform) { detail = nil }
        }
        .onChange(of: mine.sections) { _, v in
            // 调试直达：YD_AGG=download-select [YD_AGG_LIST_P=qq] → 打开该平台「我喜欢」并进入多选下载。
            guard AggDebug.screen == "download-select", detail == nil else { return }
            let p = ProcessInfo.processInfo.environment["YD_AGG_LIST_P"]
            if let l = v.first(where: { p == nil || $0.platform == p })?.liked { detail = l }
        }
        .sheet(isPresented: $showOrder) { AggPlatformOrder().presentationDetents([.medium, .large]) }
    }

    // MARK: 平台账号（折叠一行 / 展开：登录、开关、拖动排序）

    private var loggedCount: Int { YDAggCore.allPlatforms.filter(core.isLoggedIn).count }
    /// 一家都没登录时强制展开，否则找不到登录入口。
    private var accountsShown: Bool { accountsOpen || loggedCount == 0 }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "音乐平台", action: "排序") { showOrder = true }
            VStack(spacing: 0) {
                accountsHeader
                Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                LanLoginEntryRow()
                if accountsShown {
                    Divider().overlay(.white.opacity(0.1)).padding(.leading, 16)
                    ForEach(core.order, id: \.self) { p in
                        accountRow(p)
                        if loginOpen == p && !core.isLoggedIn(p) {
                            Group {
                                if p == "qishui" { QRLoginPane().colorScheme(.dark) }
                                else if p == "qq" { QQLoginPane() }
                                else if let platform = Platform(rawValue: p) { PlatformQRPane(platform: platform) }
                            }
                            .padding(.bottom, 14).transition(.opacity)
                        }
                        if p != core.order.last { Divider().overlay(.white.opacity(0.1)).padding(.leading, 38) }
                    }
                    Text("按住右侧 ≡ 拖到别的平台上调整先后：同音质先用排前面的平台放，下面的分区也按这个顺序。")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var accountsHeader: some View {
        Button {
            withAnimation(.snappy) { accountsOpen.toggle(); if !accountsOpen { loginOpen = nil } }
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    ForEach(core.order, id: \.self) { p in
                        Circle().fill(PlatformBrand.color(p)).frame(width: 9, height: 9)
                            .opacity(core.platforms.contains(p) ? 1 : core.isLoggedIn(p) ? 0.5 : 0.2)
                    }
                }
                Text(loggedCount == 0 ? "还没登录平台" : "已登录 \(loggedCount) / \(YDAggCore.allPlatforms.count) 家")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(core.platforms.map { Platform(rawValue: $0)?.name ?? $0 }.joined(separator: " › "))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                    .rotationEffect(.degrees(accountsShown ? 180 : 0))
            }
            .padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accountRow(_ p: String) -> some View {
        let logged = core.isLoggedIn(p)
        return HStack(spacing: 12) {
            Text("\(core.rank(p) + 1)").font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.4)).frame(width: 14)
            Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(PlatformBrand.name(p)).font(.system(size: 15, weight: .semibold))
                if let name = core.nickname(p) {
                    Text(name).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if logged {
                Toggle("", isOn: Binding(get: { core.isEnabled(p) }, set: { on in withAnimation(.snappy) { core.setEnabled(p, on) } }))
                    .labelsHidden().tint(PlatformBrand.color(p)).scaleEffect(0.8)
                Menu {
                    Button("退出登录", role: .destructive) {
                        Task { try? await core.signOutAndPurge(p) }   // 汽水也要删掉核心账号表里存的那份
                    }
                } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.white.opacity(0.7)) }
            } else {
                Button(loginOpen == p ? "收起" : (p == "qishui" || p == "qq" ? "登录" : "扫码登录")) { withAnimation(.snappy) { loginOpen = loginOpen == p ? nil : p } }
                    .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(PlatformBrand.color(p))
            }
            Image(systemName: "line.3.horizontal").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45)).frame(width: 28, height: 40).contentShape(Rectangle())
                .draggable(p) {
                    HStack(spacing: 8) {
                        Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
                        Text(PlatformBrand.name(p)).font(.system(size: 14, weight: .semibold))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8).background(.ultraThinMaterial, in: Capsule())
                }
        }
        .padding(.leading, 12).padding(.trailing, 8).frame(height: 52)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let from = items.first, from != p, YDAggCore.allPlatforms.contains(from) else { return false }
            withAnimation(.snappy) { core.setOrder(AggMineOrder.moving(from, onto: p, in: core.order)) }
            return true
        }
    }

    // MARK: 平台分区

    private var folded: Set<String> { Set(foldedRaw.split(separator: ",").map(String.init)) }

    private func toggleFold(_ p: String) {
        var next = folded
        if !next.insert(p).inserted { next.remove(p) }
        foldedRaw = next.sorted().joined(separator: ",")
    }

    private func platformSection(_ s: YDAggMineSection) -> some View {
        let open = !folded.contains(s.platform)
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { toggleFold(s.platform) } } label: {
                HStack(spacing: 8) {
                    Circle().fill(PlatformBrand.color(s.platform)).frame(width: 10, height: 10)
                    Text(s.nickname).font(.system(size: 17, weight: .bold)).lineLimit(1)
                    Text(PlatformBrand.name(s.platform)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    if s.loading { ProgressView().controlSize(.small).tint(.white) }
                    Text("\(s.created.count + s.collected.count + (s.liked == nil ? 0 : 1)) 个歌单")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                .padding(.top, 18).padding(.bottom, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(spacing: 0) {
                    if let liked = s.liked {
                        listRow(liked, count: s.likedCount, icon: "heart.fill")
                    }
                    if !s.created.isEmpty {
                        groupLabel("创建的歌单 · \(s.created.count)")
                        ForEach(s.created) { listRow($0) }
                    }
                    if !s.collected.isEmpty {
                        groupLabel("收藏的歌单 · \(s.collected.count)")
                        ForEach(s.collected) { listRow($0) }
                    }
                    if s.liked == nil && s.created.isEmpty && s.collected.isEmpty {
                        HStack {
                            Text(s.error.map { "加载失败：\($0)" } ?? (s.loading ? "加载中…" : "这家还没有歌单"))
                                .font(.footnote).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                            Spacer()
                            if s.error != nil { Button("重试") { Task { await mine.refresh(force: true) } }.font(.footnote.weight(.semibold)) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 14)
                    }
                }
                .padding(.vertical, 4)
                .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .transition(.opacity)
            }
        }
    }

    private func groupLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
    }

    private func listRow(_ l: YDAggMineList, count: Int? = nil, icon: String? = nil) -> some View {
        Button { detail = l } label: {
            HStack(spacing: 12) {
                CoverThumb(url: l.coverURL, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if let icon { Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.pink) }
                        Text(l.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    }
                    let n = count ?? l.trackCount
                    Text([n > 0 ? "\(n) 首" : "", l.subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 最近播放（不分平台）

    /// 每次打开「我的」页都从折叠开始（@State，不记忆）。
    @ViewBuilder private var recentSection: some View {
        if !mine.recent.isEmpty {
            HStack(spacing: 8) {
                Button { withAnimation(.snappy) { recentOpen.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text("最近播放 · \(mine.recent.count) 首").font(.system(size: 17, weight: .bold)).lineLimit(1)
                        if !mine.recentIsLocal {
                            Text("各平台记录").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                            .rotationEffect(.degrees(recentOpen ? 0 : -90))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("最近播放 \(mine.recent.count) 首，\(recentOpen ? "已展开" : "已收起")")
                if recentOpen {
                    Button("全部播放") { play(mine.recent, 0) }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
                        .buttonStyle(.plain)
                        .transition(.opacity)
                }
            }
            .padding(.top, 18).padding(.bottom, 8)
            if recentOpen {
                ForEach(Array(mine.recent.prefix(20).enumerated()), id: \.element.id) { i, s in
                    Button { play(mine.recent, i) } label: { SongRow(song: s, playing: player.current?.id == s.id) }
                        .buttonStyle(.plain)
                        .songRowMenu(s, player: player)
                }
            }
        }
    }

    private func play(_ songs: [YDSong], _ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: "最近播放")
        YDAggMine.shared.recordPlay(songs[i])
        played()
    }

    // MARK: 收藏的专辑 / 关注的歌手（多家合并）

    @ViewBuilder private var collectionsSection: some View {
        if !mine.albums.isEmpty || !mine.artists.isEmpty || mine.collectionsLoading {
            let items = collectionTab == 0 ? mine.albums : mine.artists
            HStack {
                Text("收藏").font(.system(size: 17, weight: .bold))
                Picker("", selection: $collectionTab) {
                    Text("专辑 \(mine.albums.count)").tag(0)
                    Text("歌手 \(mine.artists.count)").tag(1)
                }
                .pickerStyle(.segmented).frame(width: 170)
                Spacer()
                if mine.collectionsLoading { ProgressView().controlSize(.small).tint(.white) }
            }
            .padding(.top, 16).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(items.prefix(showAllCollections ? items.count : 8)) { collectionRow($0) }
                if items.count > 8 {
                    Button(showAllCollections ? "收起" : "展开全部 \(items.count) 个") { withAnimation(.snappy) { showAllCollections.toggle() } }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan).padding(.vertical, 10)
                }
                if items.isEmpty && !mine.collectionsLoading {
                    Text(collectionTab == 0 ? "还没收藏专辑" : "还没关注歌手").font(.footnote)
                        .foregroundStyle(.white.opacity(0.55)).padding(.vertical, 14)
                }
            }
            .padding(.vertical, 4)
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func collectionRow(_ l: YDAggMineList) -> some View {
        Button { detail = l } label: {
            HStack(spacing: 12) {
                CoverThumb(url: l.coverURL, size: 44, round: l.kind == .artist)
                VStack(alignment: .leading, spacing: 3) {
                    Text(l.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if !l.subtitle.isEmpty {
                        Text(l.subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                PlatformDots(lit: l.platforms.compactMap(Platform.init(rawValue:)))
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 歌单 / 专辑 / 歌手 点进去：封面 + 全部播放 + 歌曲列表。
struct AggMineListDetail: View {
    @ObservedObject var player: SongPlayer
    let list: YDAggMineList
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"
    /// 「下载」多选模式（AggDownload.swift）。
    @State private var selecting = AggDebug.screen == "download-select"
    @State private var queued: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: list.coverURL ?? songs.first?.coverURL, size: 100, round: list.kind == .artist)
                VStack(alignment: .leading, spacing: 8) {
                    Text(list.name).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                    HStack(spacing: 6) {
                        PlatformDots(lit: list.platforms.compactMap(Platform.init(rawValue:)))
                        Text([PlatformBrand.name(list.platform), songs.isEmpty ? "" : "\(songs.count) 首"]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                    HStack(spacing: 8) {
                        Button { play(0) } label: {
                            Label("全部播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 16).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                        }
                        .buttonStyle(.plain).disabled(songs.isEmpty)
                        Button { withAnimation(.snappy) { selecting.toggle(); queued = nil } } label: {
                            Label("下载", systemImage: "arrow.down.circle").font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 14).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain).disabled(songs.isEmpty)
                        .accessibilityIdentifier("listDownload")
                    }
                }
            }
            .padding(.vertical, 8)
            if let queued {
                Text(queued > 0 ? "已加入下载 \(queued) 首，到「我的 › 下载管理」看进度" : "没有能下载的歌")
                    .font(.system(size: 12)).foregroundStyle(.cyan).padding(.bottom, 6)
            }
            if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 12) }
            if selecting, !songs.isEmpty {
                AggDownloadSelect(songs: songs, list: list) { n in
                    withAnimation(.snappy) { selecting = false; queued = n > 0 ? n : nil }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                        Button { play(i) } label: { SongRow(song: s, index: i, playing: player.current?.id == s.id) }
                            .buttonStyle(.plain)
                            .songRowMenu(s, player: player)
                    }
                }
            }
        }
        .task(id: list.id) {
            do { songs = try await YDAggMine.shared.songs(list); status = songs.isEmpty ? "这里是空的" : "" }
            catch { status = "加载失败：\(error.localizedDescription)" }
        }
    }

    private func play(_ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: list.name)
        YDAggMine.shared.recordPlay(songs[i])
        played()
    }
}

/// 拖动排序的纯函数（单测用）：把 from 挪到 target 的位置，其余相对顺序不变。
enum AggMineOrder {
    static func moving(_ from: String, onto target: String, in order: [String]) -> [String] {
        guard let i = order.firstIndex(of: from), let j = order.firstIndex(of: target), i != j else { return order }
        var next = order
        next.remove(at: i)
        next.insert(from, at: j)
        return next
    }
}
