import CodaCore
import SwiftUI

// 专辑卡与评论（从 MusicDock.swift 拆出）

/// 专辑卡：点胶囊上的黑胶，胶囊拉高露出来。
struct AlbumCard: View {
    @ObservedObject var player: SongPlayer
    let dockCornerRadius: CGFloat
    let comments: () -> Void
    private let coverInset: CGFloat = 18
    private let coverSize: CGFloat = 116

    // 上、左同时内移，半径也减去同一个值，封面左上角与胶囊共用视觉圆心。
    private var coverCornerRadius: CGFloat { min(coverSize / 2, max(0, dockCornerRadius - coverInset)) }

    /// 多平台聚合界面开关（默认开）；关掉回旧版。
    @AppStorage("aggUI") private var aggUI = true

    var body: some View {
        let info = player.info
        return
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                CoverThumb(url: info?.albumCover ?? player.cover, size: coverSize, cornerRadius: coverCornerRadius)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 5) {
                    Text(info?.albumName.nonEmpty ?? player.title)
                        .font(.system(size: 18, weight: .bold)).lineLimit(2)
                    Text(player.artist).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    Spacer(minLength: 2)
                    if let d = info?.releaseDate { meta("发行", d.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))) }
                    if let n = info?.albumTrackCount, n > 0 { meta("曲目", "共 \(n) 首") }
                    if let g = info?.genre.nonEmpty { meta("流派", g) }
                    if let q = info?.bestQuality.nonEmpty { meta("最高", q) }
                    if aggUI { AggSourceEntry(player: player) }   // 「当前来源 ›」+ 换源面板（聚合④ AggSourceSheet.swift）
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: coverSize)
            }
            HStack(spacing: 10) {
                pill(player.liked ? "heart.fill" : "heart", tint: player.liked ? .pink : .white,
                     text: count(info?.likeCount, "喜欢")) { player.toggleLike() }
                pill("text.bubble", text: count(info?.commentCount, "评论"), action: comments)
                if let url = info?.shareURL {
                    ShareLink(item: url, subject: Text(player.title), message: Text("\(player.title) - \(player.artist)")) {
                        pillLabel("arrowshape.turn.up.right", tint: .white, text: count(info?.shareCount, "转发"))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, coverInset).padding(.top, coverInset)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func count(_ n: Int?, _ fallback: String) -> String {
        guard let n, n > 0 else { return fallback }
        return NowCapsule.short(n)
    }

    private func meta(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).foregroundStyle(.white.opacity(0.45))
            Text(v).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
        }
        .font(.system(size: 12))
    }

    private func pill(_ icon: String, tint: Color = .white, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(icon, tint: tint, text: text) }.buttonStyle(.plain)
    }

    private func pillLabel(_ icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            Text(text).font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity).frame(height: 40)
        .liquidGlass(Capsule(), interactive: true)
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// 评论（汽水热门 / 最新），玻璃底弹层。
struct CommentsSheet: View {
    let song: YDSong
    let total: Int
    @State private var latest = false
    @State private var items: [YDComment] = []
    @State private var more = false
    @State private var status = "加载中…"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("评论").font(.system(size: 18, weight: .bold))
                if total > 0 { Text(NowCapsule.short(total)).font(.subheadline).foregroundStyle(.secondary) }
                Spacer()
                Picker("", selection: $latest) { Text("热门").tag(false); Text("最新").tag(true) }
                    .pickerStyle(.segmented).frame(width: 130)
            }
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            Text("\(song.title) · \(song.artist)").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            List {
                if items.isEmpty { Text(status).foregroundStyle(.secondary).listRowBackground(Color.clear) }
                ForEach(items) { c in
                    HStack(alignment: .top, spacing: 10) {
                        AsyncImage(url: c.avatarURL) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                            .frame(width: 32, height: 32).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(c.nickname).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                                Spacer()
                                if c.likeCount > 0 {
                                    Label(NowCapsule.short(c.likeCount), systemImage: "heart").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            Text(c.content).font(.system(size: 15))
                            Text(c.date, format: .dateTime.year().month().day()).font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if more {
                    Button("加载更多") { Task { await load(reset: false) } }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
        .task(id: latest) { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if reset { items = []; status = "加载中…" }
        guard YDAggCore.shared.isActive(song.provider) else { status = "\(song.provider == "qishui" ? "汽水" : song.provider)未登录"; return }   // 统一闸门
        do {
            let page = try await YDQishui.shared.comments(song, latest: latest, offset: reset ? 0 : items.count)
            items += page.items
            more = page.more
            if items.isEmpty { status = "还没有评论" }
        } catch { status = "评论加载失败：\(error.localizedDescription)" }
    }
}
