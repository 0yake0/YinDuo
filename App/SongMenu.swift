import CodaCore
import SwiftUI

// 长按歌曲菜单：长按底栏滚筒 = 当前这首；各列表长按一首 → 系统菜单「下一首播放 / 更多…」，
// 「更多…」弹同一个液态玻璃菜单。菜单项：下一首播放 / 加入歌单 / 新建歌单 / 去歌手页 / 去专辑页。
// 加歌单、建歌单全走 YDAggSongMenu（子模块桥接，调上游五家现成接口）：
//   歌只能进它自己那家的歌单——别家要先由换源探测找到同一首（YDAggSource），找不到就置灰写原因；
//   酷狗 / 波点只能往自己建的歌单加歌，所以这里一律只列「我创建的」歌单。
// 去歌手 / 专辑：解析成聚合歌手页的路由（AggArtistRoute），交给 MusicDock 展开面板、切到「歌手」Tab 推入。

@MainActor
final class SongMenuCenter: ObservableObject {
    static let shared = SongMenuCenter()
    /// 菜单针对的歌；nil = 菜单收起。
    @Published var song: YDSong?
    /// 菜单开在哪儿：滚筒（当前这首）还是列表行。
    @Published private(set) var fromDock = false
    /// 底栏上方的一句话提示。
    @Published private(set) var toast: String?
    /// 待打开的歌手 / 专辑页（MusicPanel 切到歌手 Tab，AggArtistPage 接走后置空）。
    @Published var pendingRoute: AggArtistRoute?
    /// 面板里推着待播清单页（外观设置 → 待播清单）。
    @Published var queueOpen = ProcessInfo.processInfo.environment["YD_QUEUE"] == "1"
    private var toastTask: Task<Void, Never>?

    func present(_ song: YDSong, fromDock: Bool = false) {
        self.fromDock = fromDock
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { self.song = song }
    }

    func dismiss() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { song = nil }
    }

    func say(_ text: String) {
        toastTask?.cancel()
        withAnimation(.snappy) { toast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { toast = nil }
        }
    }

    func open(_ route: AggArtistRoute) {
        dismiss()
        pendingRoute = route
    }
}

/// 列表行长按：系统上下文菜单里放「下一首播放」，再给一个「更多…」打开液态玻璃菜单。
struct SongRowMenu: ViewModifier {
    let song: YDSong
    let player: SongPlayer

    func body(content: Content) -> some View {
        content.contextMenu {
            Button { SongMenuCenter.shared.say(player.playNext(song)) } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .disabled(player.current?.id == song.id)
            Button { SongMenuCenter.shared.present(song) } label: {
                Label("加入歌单 / 歌手 / 专辑…", systemImage: "ellipsis.circle")
            }
            DownloadMenuItems(song: song)
        }
    }
}

extension View {
    /// 歌曲列表行：长按出「下一首播放」等。
    func songRowMenu(_ song: YDSong, player: SongPlayer) -> some View { modifier(SongRowMenu(song: song, player: player)) }
}

// MARK: - 液态玻璃菜单

/// 调试直达：YD_SONG_MENU=1 起来 4 秒后对当前这首弹菜单（截图用）；=add / =create 直接进对应子页。
enum SongMenuDebug {
    static let mode = ProcessInfo.processInfo.environment["YD_SONG_MENU"]
}

struct SongMenuOverlay: View {
    @ObservedObject var player: SongPlayer
    @ObservedObject private var center = SongMenuCenter.shared
    /// 菜单宽度（= 底栏宽）和离屏幕底部的距离（压在胶囊上方）。
    let width: CGFloat
    let bottom: CGFloat

    var body: some View {
        ZStack(alignment: .bottom) {
            // 没内容时只留一个 0 尺寸的占位挂调试任务，整屏不放任何视图，免得挡住底下滚筒的触摸
            Color.clear.frame(width: 0, height: 0)
                .task {
                    guard SongMenuDebug.mode != nil else { return }
                    for _ in 0..<30 {
                        try? await Task.sleep(for: .seconds(1))
                        if let s = player.current { center.present(s, fromDock: true); return }
                    }
                }
            if let song = center.song {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { center.dismiss() }
                    .transition(.opacity)
                SongMenuCard(player: player, song: song, fromDock: center.fromDock)
                    .id(song.id)
                    .frame(width: width)
                    .padding(.bottom, bottom)
                    .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }
            if let toast = center.toast {
                Text(toast)
                    .font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .liquidGlass(Capsule())
                    .padding(.horizontal, 24)
                    .padding(.bottom, bottom + 6)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("songMenuToast")
            }
        }
        .frame(maxWidth: center.song == nil ? nil : .infinity, maxHeight: center.song == nil ? nil : .infinity, alignment: .bottom)
        .allowsHitTesting(center.song != nil)
        .foregroundStyle(.white)
    }
}

private enum SongMenuPage: Equatable { case main, playlists, create, artists, upNext }

/// 「接下来播放」列表的纯规则（scripts/test-queue-menu.sh 抽出来单测）
enum SongMenuUpNext {
    static let limit = 20
    /// 正在放的那首之后最多 limit 首的队列下标
    static func indices(index: Int, count: Int, limit: Int = limit) -> Range<Int> {
        let from = max(0, index + 1)
        guard from < count else { return from..<from }
        return from..<min(count, from + limit)
    }
}

private struct SongMenuCard: View {
    @ObservedObject var player: SongPlayer
    let song: YDSong
    let fromDock: Bool
    @ObservedObject private var menu = YDAggSongMenu.shared
    @ObservedObject private var mine = YDAggMine.shared
    @ObservedObject private var source = YDAggSource.shared
    @ObservedObject private var core = YDAggCore.shared
    @State private var page: SongMenuPage = SongMenuDebug.mode == "add" ? .playlists : SongMenuDebug.mode == "create" ? .create : .main
    @State private var busy: String?
    @State private var error: String?
    @State private var newName = ""
    @State private var newPlatform = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.12))
            Group {
                switch page {
                case .main: mainPage
                case .playlists: playlistsPage
                case .create: createPage
                case .artists: artistsPage
                case .upNext: upNextPage
                }
            }
            .transition(.opacity)
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 18).padding(.bottom, 12)
            }
        }
        .liquidGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.snappy, value: page)
        .task {
            if mine.sections.isEmpty { await menu.refreshPlaylists() }
            for p in menu.platforms where p != song.provider { _ = menu.availability(song, on: p) }
        }
    }

    // MARK: 头

    private var header: some View {
        HStack(spacing: 12) {
            if page != .main {
                Button { page = .main; error = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold)).frame(width: 30, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("songMenuBack")
            }
            CoverThumb(url: song.coverURL, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                Text("\(song.title) · \(song.artist)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 4)
            PlatformDots(lit: [Platform(rawValue: song.provider) ?? .qishui])
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var title: String {
        switch page {
        case .main: fromDock ? "正在播放" : "这首歌"
        case .playlists: "加入歌单"
        case .create: "新建歌单"
        case .artists: "去歌手页"
        case .upNext: "接下来播放"
        }
    }

    // MARK: 主菜单

    private var isCurrent: Bool { player.current?.id == song.id }

    private var mainPage: some View {
        VStack(spacing: 0) {
            if fromDock {
                // 底栏滚筒长按：看接下来放什么（点一首直接跳过去）
                item("接下来播放", icon: "list.bullet", note: upNextNote, chevron: true, id: "songMenuUpNext") { page = .upNext }
            } else {
                item("下一首播放", icon: "text.line.first.and.arrowtriangle.forward",
                     note: isCurrent ? "正在放的就是这首；在列表里长按别的歌用这项" : nil, id: "songMenuNext") {
                    SongMenuCenter.shared.say(player.playNext(song))
                    SongMenuCenter.shared.dismiss()
                }
                .disabled(isCurrent)
            }
            item("加入歌单", icon: "text.badge.plus", note: addNote, chevron: true, id: "songMenuAdd") { page = .playlists }
                .disabled(menu.platforms.isEmpty)
            item("新建歌单", icon: "plus.rectangle.on.rectangle", note: createNote, chevron: true, id: "songMenuCreate") {
                newPlatform = defaultCreatePlatform
                page = .create
            }
            .disabled(menu.platforms.allSatisfy { menu.createBlocker($0) != nil })
            let names = menu.artistNames(song)
            item("去歌手页", icon: "music.mic", note: names.joined(separator: " / "), chevron: names.count > 1,
                 busy: busy == "artist", id: "songMenuArtist") {
                if names.count > 1 { page = .artists } else if let n = names.first { goArtist(n) }
            }
            .disabled(names.isEmpty)
            item("去专辑页", icon: "square.stack", note: song.album.isEmpty ? "这首没有专辑信息" : song.album,
                 busy: busy == "album", id: "songMenuAlbum") { goAlbum() }
                .disabled(song.album.isEmpty && busy == nil)
        }
        .padding(.vertical, 6)
    }

    private var addNote: String? {
        if menu.platforms.isEmpty { return "还没登录任何平台" }
        let ok = menu.platforms.filter { menu.availability(song, on: $0, probe: false).song != nil }
        return ok.isEmpty ? "正在查各家有没有这首…" : "可加到：" + ok.map(core.name).joined(separator: "、")
    }

    private var createNote: String? {
        let ok = menu.platforms.filter { menu.createBlocker($0) == nil }
        return ok.isEmpty ? "没有能建歌单的已登录平台" : "建在：" + ok.map(core.name).joined(separator: " / ")
    }

    // MARK: 加入歌单

    private var playlistsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(menu.platforms, id: \.self) { p in
                    platformBlock(p)
                }
                if mine.isRefreshing && mine.sections.isEmpty {
                    HStack { ProgressView().tint(.white); Text("正在读歌单…").font(.footnote) }.padding(16)
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxHeight: 360)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func platformBlock(_ p: String) -> some View {
        let state = menu.availability(song, on: p, probe: false)
        HStack(spacing: 6) {
            AggPlatformLabel(platform: p, selected: true)
            Spacer()
            if case .searching = state { ProgressView().scaleEffect(0.6).tint(.white) }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
        if let target = state.song {
            let lists = menu.playlists(on: p)
            if lists.isEmpty {
                Text(mine.isRefreshing ? "正在读这家的歌单…" : "这家还没有自建歌单，用「新建歌单」建一个")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).padding(.horizontal, 18).padding(.vertical, 6)
            }
            ForEach(lists) { l in
                Button { add(target, to: l) } label: {
                    HStack(spacing: 10) {
                        CoverThumb(url: l.coverURL, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(l.trackCount > 0 ? "\(l.trackCount) 首" : "空歌单").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                        }
                        Spacer()
                        if busy == l.id { ProgressView().tint(.white).scaleEffect(0.7) } else {
                            Image(systemName: "plus.circle").foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy != nil)
                .accessibilityIdentifier("songMenuList.\(l.name)")
            }
            if target.provider != song.provider {
                Text("这家用的是匹配到的同一首：\(target.title) · \(target.artist)")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).padding(.horizontal, 18).padding(.bottom, 4)
            }
        } else {
            Text(state.reason ?? "")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                .padding(.horizontal, 18).padding(.vertical, 6)
        }
    }

    // MARK: 新建歌单

    private var defaultCreatePlatform: String {
        let ok = menu.platforms.filter { menu.createBlocker($0) == nil }
        if ok.contains(song.provider) { return song.provider }
        return ok.first { menu.availability(song, on: $0, probe: false).song != nil } ?? ok.first ?? ""
    }

    private var createPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(menu.platforms, id: \.self) { p in
                        let blocked = menu.createBlocker(p) != nil
                        Button { newPlatform = p; error = nil } label: {
                            HStack(spacing: 5) {
                                Circle().fill(PlatformBrand.color(p)).frame(width: 8, height: 8)
                                Text(core.name(p)).font(.system(size: 13, weight: newPlatform == p ? .bold : .medium))
                            }
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(.white.opacity(newPlatform == p ? 0.22 : 0.06)))
                            .opacity(blocked ? 0.4 : 1)
                        }
                        .buttonStyle(.plain)
                        .disabled(blocked)
                        .accessibilityIdentifier("songMenuPlatform.\(p)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            TextField("歌单名字", text: $newName)
                .focused($nameFocused)
                .submitLabel(.done)
                .padding(.horizontal, 14).frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
                .padding(.horizontal, 16)
                .accessibilityIdentifier("songMenuNewName")
            let target = newPlatform.isEmpty ? nil : menu.availability(song, on: newPlatform, probe: false)
            Text(createHint(target))
                .font(.system(size: 12)).foregroundStyle(target?.song == nil ? .orange : .white.opacity(0.55))
                .padding(.horizontal, 18)
            Button { create(target?.song) } label: {
                HStack {
                    if busy == "create" { ProgressView().tint(.white) }
                    Text(target?.song == nil ? "只建空歌单" : "新建并加入这首").font(.system(size: 15, weight: .bold))
                }
                .frame(maxWidth: .infinity).frame(height: 44)
                .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.45))
            }
            .buttonStyle(.plain)
            .disabled(busy != nil || newPlatform.isEmpty || newName.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding(.horizontal, 16).padding(.bottom, 14)
            .accessibilityIdentifier("songMenuCreateGo")
        }
        .padding(.top, 12)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { nameFocused = true } }
    }

    private func createHint(_ state: YDSongMenuAvailability?) -> String {
        guard let state else { return "先选一个平台" }
        if let s = state.song {
            return s.provider == song.provider ? "建在\(core.name(newPlatform))，建好把这首加进去"
                : "\(core.name(newPlatform))有同一首（\(s.title) · \(s.artist)），建好加进去"
        }
        if case .searching = state { return "正在查\(core.name(newPlatform))有没有这首…" }
        return "\(state.reason ?? "这家没有这首")：只能建个空歌单"
    }

    // MARK: 接下来播放

    private var upNextRange: Range<Int> { SongMenuUpNext.indices(index: player.index, count: player.queue.count) }

    private var upNextNote: String {
        guard let i = upNextRange.first else { return "后面没有歌了" }
        let s = player.queue[i]
        return "下一首：\(s.title)" + (s.artist.isEmpty ? "" : " · \(s.artist)")
    }

    private var upNextPage: some View {
        let range = upNextRange
        return Group {
            if range.isEmpty {
                Text("后面没有歌了").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
                    .accessibilityIdentifier("songMenuUpNextEmpty")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(range), id: \.self) { i in
                            upNextRow(i)
                        }
                    }
                    .padding(.vertical, 6)
                }
                // 行高 40 + 上下 7 = 54：高度按行数算死，最多露 ~6.5 行，多的滚
                .frame(height: min(360, CGFloat(range.count) * 54 + 12))
            }
        }
    }

    private func upNextRow(_ i: Int) -> some View {
        let s = player.queue[i]
        return Button {
            SongMenuCenter.shared.dismiss()
            player.jump(to: i)
        } label: {
            HStack(spacing: 12) {
                CoverThumb(url: s.coverURL, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(s.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 18).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("songMenuUpNext.\(i)")
    }

    // MARK: 多位歌手

    private var artistsPage: some View {
        VStack(spacing: 0) {
            ForEach(menu.artistNames(song), id: \.self) { n in
                item(n, icon: "music.mic", busy: busy == "artist:\(n)", id: "songMenuArtist.\(n)") { goArtist(n) }
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: 行

    private func item(_ title: String, icon: String, note: String? = nil, chevron: Bool = false, busy spinning: Bool = false,
                      id: String, action: @escaping () -> Void) -> some View {
        SongMenuItem(title: title, icon: icon, note: note, chevron: chevron, spinning: spinning, action: action)
            .disabled(busy != nil && !spinning)
            .accessibilityIdentifier(id)
    }

    // MARK: 动作

    private func add(_ target: YDSong, to list: YDAggMineList) {
        busy = list.id; error = nil
        Task {
            do {
                try await menu.add(target, to: list)
                SongMenuCenter.shared.say("已加入「\(list.name)」（\(core.name(list.platform))）")
                SongMenuCenter.shared.dismiss()
            } catch {
                self.error = "没加进去：\(error.localizedDescription)"
            }
            busy = nil
        }
    }

    private func create(_ target: YDSong?) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = newPlatform
        busy = "create"; error = nil; nameFocused = false
        Task {
            do {
                if let target {
                    try await menu.create(name, on: p, adding: target)
                    SongMenuCenter.shared.say("已在\(core.name(p))新建「\(name)」并加入这首")
                } else {
                    _ = try await menu.createPlaylist(name, on: p)
                    await menu.refreshPlaylists()
                    SongMenuCenter.shared.say("已在\(core.name(p))新建空歌单「\(name)」")
                }
                SongMenuCenter.shared.dismiss()
            } catch {
                self.error = "没建成：\(error.localizedDescription)"
            }
            busy = nil
        }
    }

    private func goArtist(_ name: String) {
        busy = page == .artists ? "artist:\(name)" : "artist"; error = nil
        Task {
            do { SongMenuCenter.shared.open(.artist(try await menu.artist(name, of: song))) }
            catch { self.error = error.localizedDescription }
            busy = nil
        }
    }

    private func goAlbum() {
        busy = "album"; error = nil
        Task {
            do { SongMenuCenter.shared.open(.album(try await menu.album(of: song))) }
            catch { self.error = error.localizedDescription }
            busy = nil
        }
    }
}

private struct SongMenuItem: View {
    let title: String
    let icon: String
    var note: String?
    var chevron = false
    var spinning = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    if let note, !note.isEmpty {
                        Text(note).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if spinning { ProgressView().tint(.white).scaleEffect(0.75) }
                else if chevron { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.4)) }
            }
            .padding(.horizontal, 18).frame(minHeight: 50)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}
