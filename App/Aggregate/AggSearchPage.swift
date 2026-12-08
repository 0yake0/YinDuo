import CodaCore
import SwiftUI

// 搜索页（聚合①）。门面：YinDuoBridge/YDAggSearch.swift。
// 顶部 Tab：「聚合」+ 每个已登录平台（顺序 = AggregateMode.order，色点）。
// 空搜索框：搜索历史（共用 20 条，单删 / 清空）→ 热门搜索 → 热歌榜（横滑切榜，点歌即播）。
// 输入中：联想；回车 / 点词：聚合走 AggregateSearch 合并去重（同曲一行 + 色点 + 最高音质小标），平台 Tab 只搜这一家。
// 调试：YD_AGG=search [YD_AGG_SCOPE=qq] [YD_AGG_Q=晴天]。

struct AggSearchPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var history = YDSearchHistory.shared
    @ObservedObject private var agg = YDAggSearch.shared
    /// "" = 聚合；否则平台 id。
    @State private var scope = ""
    @State private var keyword = ""
    /// 已提交搜索的词；输入框跟它不同时显示联想。
    @State private var query = ""
    @State private var results: [YDAggSong] = []
    @Environment(\.panelColumns) private var columns
    @State private var hasMore = false
    @State private var loading = false
    @State private var status = ""
    @State private var searchToken = UUID()
    @State private var suggestions: [YDAggWord] = []
    @State private var hotWords: [String: [YDAggWord]] = [:]
    @State private var charts: [String: [YDAggChart]] = [:]
    @State private var chartPick: [String: Int] = [:]
    @State private var chartSongs: [Int: [YDAggSong]] = [:]
    @State private var chartError: [String: String] = [:]
    @State private var editingHistory = false

    private var aggScope: YDAggScope { scope.isEmpty ? .all : .platform(scope) }
    private var typing: Bool {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        return !k.isEmpty && k != query
    }

    var body: some View {
        VStack(spacing: 0) {
            aggSearchTabs
            GlassField(text: $keyword, prompt: scope.isEmpty ? "搜歌名 / 歌手（\(core.platforms.count) 个平台一起搜）" : "只搜\(core.name(scope))",
                       onSubmit: { aggSearchRun(keyword) })
                .padding(.horizontal, 16).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if core.platforms.isEmpty {
                        AggLoginHint { UserDefaults.standard.set(PanelTab.mine.rawValue, forKey: "panelTab") }
                    } else if typing {
                        aggSuggestList
                    } else if !query.isEmpty {
                        aggResultList
                    } else {
                        aggHistoryBlock
                        aggHotWordsBlock
                        aggChartsBlock
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .task(id: scope) { await aggLoadEmptyState() }
        .task(id: keyword) { await aggLoadSuggestions() }
        .onChange(of: keyword) { _, k in if k.trimmingCharacters(in: .whitespaces).isEmpty { aggClearResults() } }
        .onChange(of: core.platforms) { _, ps in if !scope.isEmpty, !ps.contains(scope) { scope = "" } }
        .onAppear {
            guard AggDebug.tab == .search, query.isEmpty else { return }
            let env = ProcessInfo.processInfo.environment
            if let s = env["YD_AGG_SCOPE"], core.platforms.contains(s) { scope = s }
            if let q = env["YD_AGG_Q"], !q.isEmpty { aggSearchRun(q) }
        }
    }

    // MARK: 顶部 Tab

    private var aggSearchTabs: some View {
        AggScopeTabs(scope: scope) { id in
            scope = id
            if !query.isEmpty { aggSearchRun(query) }
        }
    }

    // MARK: 空搜索框：历史 / 热搜 / 热歌榜

    @ViewBuilder private var aggHistoryBlock: some View {
        if !history.items.isEmpty {
            HStack {
                Text("搜索历史").font(.system(size: 17, weight: .bold))
                Spacer()
                if editingHistory {
                    Button("全部清空") { history.clear(); editingHistory = false }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.red.opacity(0.9))
                    Button("完成") { editingHistory = false }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan).padding(.leading, 12)
                } else {
                    Button { editingHistory = true } label: { Image(systemName: "trash").font(.system(size: 14)) }
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.top, 14).padding(.bottom, 8)
            AggSearchWrap(spacing: 8) {
                ForEach(history.items, id: \.self) { w in
                    AggSearchChip(text: w, deletable: editingHistory) {
                        if editingHistory { history.remove(w) } else { aggSearchRun(w) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var aggHotWordsBlock: some View {
        let words = hotWords[scope] ?? []
        SectionHeader(title: scope.isEmpty ? "热门搜索 · 各家合并" : "热门搜索")
        if words.isEmpty {
            Text(hotWords[scope] == nil ? "加载中…" : "这家暂时没给热搜词")
                .font(.footnote).foregroundStyle(.white.opacity(0.5))
        } else {
            let columns = [GridItem(.flexible(), spacing: 10, alignment: .leading), GridItem(.flexible(), spacing: 10, alignment: .leading)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
                ForEach(Array(words.enumerated()), id: \.element.id) { i, w in
                    Button { aggSearchRun(w.text) } label: {
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.system(size: 14, weight: .heavy).monospacedDigit())
                                .foregroundStyle(i < 3 ? Color.orange : .white.opacity(0.4)).frame(width: 20, alignment: .leading)
                            Text(w.text).font(.system(size: 14, weight: i < 3 ? .semibold : .regular)).lineLimit(1)
                            if scope.isEmpty { AggSearchDots(platforms: w.platforms, size: 6) }
                            Spacer(minLength: 0)
                        }
                        .frame(height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var aggChartsBlock: some View {
        let ps = scope.isEmpty ? core.platforms : [scope]
        ForEach(ps, id: \.self) { p in
            HStack(spacing: 6) {
                if scope.isEmpty { Circle().fill(PlatformBrand.color(p)).frame(width: 8, height: 8) }
                Text(scope.isEmpty ? "\(core.name(p)) · 热歌榜" : "热歌榜").font(.system(size: 17, weight: .bold))
                Spacer()
            }
            .padding(.top, 18).padding(.bottom, 8)
            aggChartBody(p)
        }
    }

    @ViewBuilder private func aggChartBody(_ p: String) -> some View {
        if let err = chartError[p] {
            Button { Task { await aggLoadCharts(p, force: true) } } label: {
                Label("\(err)，点这里重试", systemImage: "arrow.clockwise").font(.footnote)
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
        } else if let list = charts[p], !list.isEmpty {
            let pick = min(chartPick[p] ?? 0, list.count - 1)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, c in
                        Button { chartPick[p] = i } label: {
                            Text(c.name).font(.system(size: 13, weight: i == pick ? .bold : .medium)).lineLimit(1)
                                .padding(.horizontal, 12).frame(height: 30)
                                .foregroundStyle(i == pick ? .white : .white.opacity(0.7))
                                .liquidGlass(Capsule(), interactive: true, tint: i == pick ? PlatformBrand.color(p).opacity(0.45) : nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            let chart = list[pick]
            if let songs = chartSongs[chart.id] {
                let shown = Array(songs.prefix(scope.isEmpty ? 5 : 10))
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                        Button { aggPlay(shown, i, "\(core.name(p)) · \(chart.name)") } label: {
                            AggSearchSongRow(item: s, index: i, showDots: false, playing: player.current?.id == s.id)
                        }
                        .buttonStyle(.plain)
                        .songRowMenu(s.song, player: player)
                    }
                }
                .padding(.top, 6)
                if songs.isEmpty { Text("这个榜暂时没拉到歌").font(.footnote).foregroundStyle(.white.opacity(0.5)).padding(.top, 8) }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
                    .task(id: chart.id) { await aggLoadChartSongs(chart) }
            }
        } else if charts[p] != nil {
            Text("这家没有榜单").font(.footnote).foregroundStyle(.white.opacity(0.5))
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
        }
    }

    // MARK: 联想 / 结果

    @ViewBuilder private var aggSuggestList: some View {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 0) {
            aggSuggestRow(text: k, platforms: [], bold: true)
            ForEach(suggestions.filter { $0.text != k }) { w in
                aggSuggestRow(text: w.text, platforms: scope.isEmpty ? w.platforms : [], bold: false)
            }
        }
        .padding(.top, 6)
    }

    private func aggSuggestRow(text: String, platforms: [String], bold: Bool) -> some View {
        Button { aggSearchRun(text) } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
                Text(text).font(.system(size: 15, weight: bold ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(bold ? .cyan : .white)
                Spacer()
                AggSearchDots(platforms: platforms, size: 6)
                Image(systemName: "arrow.up.left").font(.system(size: 12)).foregroundStyle(.white.opacity(0.35))
            }
            .frame(height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5) }
    }

    @ViewBuilder private var aggResultList: some View {
        if !status.isEmpty {
            Text(status).font(.footnote).foregroundStyle(.white.opacity(0.55)).padding(.top, 8)
        }
        if !results.isEmpty {
            HStack(spacing: 6) {
                if scope.isEmpty {
                    Text("色点 = 哪几家有 · 小标 = 已知最高音质").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                Button("全部播放") { aggPlay(results, 0, "搜索 · \(query)") }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
            }
            .padding(.top, 4)
        }
        // 内屏竖屏：结果两列排（宽屏一行一首太空）
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: max(1, columns)), spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.element.id) { i, s in
                Button { aggPlay(results, i, "搜索 · \(query)") } label: {
                    AggSearchSongRow(item: aggLive(s), index: nil, showDots: scope.isEmpty, playing: player.current?.id == s.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(s.song, player: player)
                .onAppear { if i == results.count - 1, hasMore, !loading { aggLoadMore() } }
            }
        }
        .padding(.top, 4)
        if loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16) }
    }

    /// 聚合结果：慢平台晚到会补色点 / 音质，从门面实时取。
    private func aggLive(_ s: YDAggSong) -> YDAggSong {
        guard scope.isEmpty else { return s }
        var s = s
        if let ps = agg.mergedPlatforms[s.id] { s.platforms = ps }
        if let q = agg.bestQuality[s.id] { s.quality = q }
        return s
    }

    // MARK: 动作

    private func aggPlay(_ list: [YDAggSong], _ i: Int, _ name: String) {
        player.playList(list.map(\.song), start: i, name: name)
        played()
    }

    private func aggClearResults() {
        query = ""; results = []; hasMore = false; status = ""; loading = false; searchToken = UUID()
    }

    private func aggSearchRun(_ text: String) {
        let k = text.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        history.add(k)
        editingHistory = false
        query = k
        if keyword != k { keyword = k }
        results = []; hasMore = false; loading = true
        status = scope.isEmpty ? "\(core.platforms.count) 个平台一起搜…" : "搜\(core.name(scope))…"
        let token = UUID(); searchToken = token
        let sc = aggScope, label = scope
        Task {
            do {
                let page = try await agg.search(k, scope: sc, offset: 0)
                guard token == searchToken else { return }
                results = page.songs; hasMore = page.hasMore
                status = aggStatus(label, page.failed)
            } catch {
                guard token == searchToken else { return }
                status = "搜索失败：\(error.localizedDescription)"
            }
            if token == searchToken { loading = false }
        }
    }

    private func aggLoadMore() {
        let token = searchToken, k = query, sc = aggScope, label = scope, offset = results.count
        loading = true
        Task {
            let page = try? await agg.search(k, scope: sc, offset: offset)
            guard token == searchToken else { return }
            loading = false
            guard let page else { hasMore = false; return }
            let have = Set(results.map(\.id))
            results += page.songs.filter { !have.contains($0.id) }
            hasMore = page.hasMore && !page.songs.isEmpty
            status = aggStatus(label, page.failed)
        }
    }

    private func aggStatus(_ label: String, _ failed: [String]) -> String {
        let tail = failed.isEmpty ? "" : "（\(failed.map(core.name).joined(separator: "、"))没给结果或超时）"
        if results.isEmpty { return "没搜到\(tail)" }
        return label.isEmpty ? "\(core.platforms.count) 家合并去重 · \(results.count) 首\(tail)" : "\(core.name(label)) · \(results.count) 首"
    }

    private func aggLoadSuggestions() async {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, k != query else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let words = await agg.suggest(k, scope: aggScope, limit: 6)
        guard !Task.isCancelled else { return }
        suggestions = Array(words.prefix(12))
    }

    private func aggLoadEmptyState() async {
        let s = scope
        let ps = s.isEmpty ? core.platforms : [s]
        await withTaskGroup(of: Void.self) { group in
            if hotWords[s] == nil {
                group.addTask { @MainActor in hotWords[s] = await agg.hotWords(scope: s.isEmpty ? .all : .platform(s)) }
            }
            for p in ps where charts[p] == nil {
                group.addTask { @MainActor in await aggLoadCharts(p) }
            }
        }
    }

    private func aggLoadCharts(_ p: String, force: Bool = false) async {
        if force { charts[p] = nil; chartError[p] = nil }
        do {
            let list = try await agg.hotCharts(p)
            charts[p] = list
            chartError[p] = nil
            if let first = list.first { await aggLoadChartSongs(first) }
        } catch {
            chartError[p] = "榜单没拉到"
        }
    }

    private func aggLoadChartSongs(_ c: YDAggChart) async {
        guard chartSongs[c.id] == nil else { return }
        chartSongs[c.id] = (try? await agg.chartTracks(c)) ?? []
    }
}

// MARK: - 小件

/// 一首歌一行：封面 / 歌名 / 歌手·专辑 / 音质小标 + 平台色点。
/// 「聚合 + 各已登录平台」顶部 Tab（搜索页、今天页共用一条）。
struct AggScopeTabs: View {
    let scope: String
    let select: (String) -> Void
    @ObservedObject private var core = YDAggCore.shared

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                button("") {
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 11, weight: .bold))
                        Text("音多").font(.system(size: 14, weight: scope.isEmpty ? .bold : .medium))
                    }
                    .foregroundStyle(scope.isEmpty ? .white : .white.opacity(0.6))
                }
                ForEach(core.platforms, id: \.self) { p in
                    button(p) { AggPlatformLabel(platform: p, selected: scope == p) }
                }
            }
            .padding(.horizontal, 20).frame(height: 34)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 6)
    }

    private func button<L: View>(_ id: String, @ViewBuilder label: () -> L) -> some View {
        Button {
            guard scope != id else { return }
            withAnimation(.snappy) { select(id) }
        } label: {
            label().padding(.vertical, 6)
                .overlay(alignment: .bottom) {
                    if scope == id { Capsule().fill(id.isEmpty ? .white : PlatformBrand.color(id)).frame(height: 2.5).offset(y: 4) }
                }
        }
        .buttonStyle(.plain)
    }
}

struct AggSearchSongRow: View {
    let item: YDAggSong
    var index: Int?
    var showDots = true
    var playing = false
    @ObservedObject private var offline = YDAggOffline.shared   // 置灰 / 改用（探测定论后由 settle 发布，不盯整张探测表）
    var body: some View {
        let state = offline.state(item.song)
        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)").font(.system(size: 14, weight: .heavy).monospacedDigit())
                    .foregroundStyle(index < 3 ? Color.orange : .white.opacity(0.45)).frame(width: 22)
            }
            CoverThumb(url: item.song.coverURL, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.song.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(playing ? .cyan : .white)
                Text(item.song.album.isEmpty ? item.song.artist : "\(item.song.artist) · \(item.song.album)")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                AggOfflineNote(state: state)
            }
            Spacer(minLength: 6)
            if playing { Image(systemName: "waveform").foregroundStyle(.cyan).symbolEffect(.variableColor.iterative) }
            VStack(alignment: .trailing, spacing: 5) {
                if let q = item.quality { AggSearchQualityTag(quality: q, withPlatform: showDots && item.platforms.count > 1) }
                if showDots { AggSearchDots(platforms: item.platforms) }
            }
        }
        .padding(.vertical, 6)
        .opacity(state.isGrey ? 0.4 : 1)
        .contentShape(Rectangle())
        .onAppear { offline.resolve(item.song) }
    }
}

/// 音质小标「Hi-Res · 网易云」：无损及以上金色。
struct AggSearchQualityTag: View {
    let quality: YDAggQuality
    var withPlatform = false
    var body: some View {
        Text(withPlatform ? "\(quality.title) · \(Platform(rawValue: quality.platform)?.name ?? quality.platform)" : quality.title)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(quality.isLossless ? .yellow : .white.opacity(0.85))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.35), lineWidth: 0.8))
            .fixedSize()
    }
}

/// 平台色点（按用户排的平台顺序）。
struct AggSearchDots: View {
    let platforms: [String]
    var size: CGFloat = 7
    var body: some View {
        HStack(spacing: 4) {
            ForEach(platforms.sorted { YDAggCore.shared.rank($0) < YDAggCore.shared.rank($1) }, id: \.self) {
                Circle().fill(PlatformBrand.color($0)).frame(width: size, height: size)
            }
        }
    }
}

/// 历史词胶囊；编辑态带 ×，点一下删一条。
struct AggSearchChip: View {
    let text: String
    var deletable = false
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            HStack(spacing: 5) {
                Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if deletable { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.6)) }
            }
            .padding(.horizontal, 12).frame(height: 30)
            .liquidGlass(Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// 自动换行排列（历史词按字数长短排，不等宽）。
struct AggSearchWrap: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                let w = min(s.width, bounds.width)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: w, height: s.height))
                x += w + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var cur: [Int] = [], w: CGFloat = 0, h: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let need = cur.isEmpty ? min(s.width, width) : w + spacing + s.width
            if !cur.isEmpty, need > width {
                rows.append((cur, w, h)); cur = [i]; w = min(s.width, width); h = s.height
            } else {
                cur.append(i); w = need; h = max(h, s.height)
            }
        }
        if !cur.isEmpty { rows.append((cur, w, h)) }
        return rows
    }
}
