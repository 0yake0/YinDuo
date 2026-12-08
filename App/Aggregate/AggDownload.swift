import CodaCore
import SwiftUI

// 下载：单曲「下载」、歌单多选批量下载、「我的 › 下载管理」。
// 下载栈复用上游 DownloadManager（桥接 YinDuoBridge/YDDownload.swift，独立目录、只下官方普通文件）。
// 已下载的歌播放时最先用本地文件（PlatformSources.local / AggPlayback.load），断网也能放。

enum AggDownloadPrefs {
    /// 默认下载音质上限（standard / exhigh / lossless / hires）。
    static var quality: String { UserDefaults.standard.string(forKey: YDDownload.qualityKey) ?? "lossless" }
}

/// 行尾小图标：已下载 = 实心箭头；下载中 = 空心；无可用源 = 感叹号。
struct DownloadBadge: View {
    let song: YDSong
    @ObservedObject private var dl = YDDownload.shared
    var body: some View {
        if dl.isDownloaded(song) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(.cyan.opacity(0.9))
                .accessibilityLabel("已下载")
        } else if dl.isPending(song) {
            Image(systemName: "arrow.down.circle.dotted").font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
                .accessibilityLabel("下载中")
        }
    }
}

/// 列表行下面一行小字：「该平台加密，已改用 QQ」/「无可用源」。
struct DownloadNoteLine: View {
    let song: YDSong
    @ObservedObject private var dl = YDDownload.shared
    var body: some View {
        if let n = dl.note(song), !n.text.isEmpty {
            Text(n.text).font(.system(size: 11)).foregroundStyle(n.platform.isEmpty ? .orange : .white.opacity(0.5)).lineLimit(1)
        }
    }
}

/// 长按菜单里的「下载」（SongRow 统一带上）。
struct DownloadMenuItems: View {
    let song: YDSong
    @ObservedObject private var dl = YDDownload.shared
    var body: some View {
        if dl.isDownloaded(song) {
            Button(role: .destructive) {
                Task { if let id = YDDownload.trackID(song) { await dl.delete(trackIDs: [id]) } }
            } label: { Label("删除下载", systemImage: "trash") }
        } else if dl.isPending(song) {
            Label("下载中…", systemImage: "arrow.down.circle.dotted")
        } else {
            Button {
                Task { await dl.enqueue([song], collection: nil, name: nil, quality: AggDownloadPrefs.quality) }
            } label: { Label("下载（\(YDDownload.qualityName(AggDownloadPrefs.quality))）", systemImage: "arrow.down.circle") }
        }
    }
}

/// 专辑卡上的单曲下载按钮（当前播放的歌）。
struct AggDownloadButton: View {
    let song: YDSong
    @ObservedObject private var dl = YDDownload.shared
    var body: some View {
        Button {
            guard !dl.isDownloaded(song), !dl.isPending(song) else { return }
            Task { await dl.enqueue([song], collection: nil, name: nil, quality: AggDownloadPrefs.quality) }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: dl.isDownloaded(song) ? "arrow.down.circle.fill" : dl.isPending(song) ? "arrow.down.circle.dotted" : "arrow.down.circle")
                Text(dl.isDownloaded(song) ? "已下载" : dl.isPending(song) ? "下载中" : "下载")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(dl.isDownloaded(song) ? .cyan : .white.opacity(0.8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("albumDownload")
    }
}

// MARK: - 歌单多选下载

/// 歌单详情里「下载」进入的多选模式：勾选、全选 / 反选、已选 N 首 + 预计大小、音质上限，确认后批量入队。
struct AggDownloadSelect: View {
    let songs: [YDSong]
    let list: YDAggMineList
    let done: (Int) -> Void
    @ObservedObject private var dl = YDDownload.shared
    @State private var picked: Set<String>
    @State private var quality = AggDownloadPrefs.quality

    init(songs: [YDSong], list: YDAggMineList, done: @escaping (Int) -> Void) {
        self.songs = songs; self.list = list; self.done = done
        // 默认全选还没下载的。
        _picked = State(initialValue: Set(songs.filter { !YDDownload.shared.isDownloaded($0) }.map(\.id)))
    }

    private var chosen: [YDSong] { songs.filter { picked.contains($0.id) } }
    private var bytes: Int64 { chosen.reduce(0) { $0 + YDDownload.estimatedBytes(duration: $1.duration, quality: quality) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(picked.count == songs.count ? "全不选" : "全选") {
                    picked = picked.count == songs.count ? [] : Set(songs.map(\.id))
                }
                Button("反选") { picked = Set(songs.map(\.id)).subtracting(picked) }
                Spacer()
                Button("取消") { done(0) }.foregroundStyle(.white.opacity(0.7))
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.cyan).buttonStyle(.plain)
            HStack(spacing: 8) {
                Text("音质上限").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                Picker("音质上限", selection: $quality) {
                    ForEach(YDDownload.qualities, id: \.self) { Text(YDDownload.qualityName($0)).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Button {
                let go = chosen
                Task {
                    let n = await dl.enqueue(go, collection: list.id, name: list.name, quality: quality)
                    done(n)
                }
            } label: {
                Text(chosen.isEmpty ? "选择要下载的歌" : "下载已选 \(chosen.count) 首 · 约 \(YDDownload.sizeText(bytes))")
                    .font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 44)
                    .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(chosen.isEmpty ? 0.1 : 0.45))
            }
            .buttonStyle(.plain).disabled(chosen.isEmpty)
            .accessibilityIdentifier("downloadConfirm")
            LazyVStack(spacing: 0) {
                ForEach(songs) { s in
                    Button { toggle(s) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: picked.contains(s.id) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20)).foregroundStyle(picked.contains(s.id) ? .cyan : .white.opacity(0.4))
                            SongRow(song: s)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func toggle(_ s: YDSong) {
        if picked.contains(s.id) { picked.remove(s.id) } else { picked.insert(s.id) }
    }
}

// MARK: - 下载管理

/// 「我的 › 下载管理」：进行中（进度、暂停 / 继续 / 取消）、已下载（按歌单分组、删除、占用空间）、默认下载音质。
struct AggDownloadsPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var dl = YDDownload.shared
    @AppStorage(YDDownload.qualityKey) private var quality = "lossless"
    @State private var confirmClear = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "默认下载音质")
            Picker("默认下载音质", selection: $quality) {
                ForEach(YDDownload.qualities, id: \.self) { Text(YDDownload.qualityName($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("只下官方接口给的普通文件（mp3 / flac / m4a）；某平台给的是加密格式就自动换一家，都没有则标「无可用源」。")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).padding(.top, 6)

            let tasks = dl.tasks
            SectionHeader(title: "进行中 \(tasks.count)", action: tasks.isEmpty ? nil : (tasks.contains { !$0.paused } ? "全部暂停" : "全部继续")) {
                Task { if tasks.contains(where: { !$0.paused }) { await dl.pauseAll() } else { await dl.resumeAll() } }
            }
            if tasks.isEmpty {
                Text("没有正在下载的歌").font(.footnote).foregroundStyle(.white.opacity(0.5)).padding(.vertical, 6)
            }
            ForEach(tasks) { taskRow($0) }

            SectionHeader(title: "已下载 \(dl.downloadedCount) 首 · \(YDDownload.sizeText(dl.totalBytes))",
                          action: dl.downloadedCount == 0 ? nil : "全部删除") { confirmClear = true }
            if dl.downloadedCount == 0 {
                Text("还没有下载的歌。在歌单里点「下载」多选，或长按一首歌选「下载」。")
                    .font(.footnote).foregroundStyle(.white.opacity(0.5)).padding(.vertical, 6)
            }
            ForEach(dl.groups) { g in
                HStack {
                    Text(g.name).font(.system(size: 15, weight: .semibold))
                    Text("\(g.songs.count) 首 · \(YDDownload.sizeText(g.bytes))").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Button("播放") { play(g.songs.map(\.song), name: g.name) }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan).buttonStyle(.plain)
                }
                .padding(.top, 12).padding(.bottom, 4)
                ForEach(g.songs) { item in doneRow(item, group: g) }
            }
        }
        .confirmationDialog("删除全部下载？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("删除 \(dl.downloadedCount) 首（\(YDDownload.sizeText(dl.totalBytes))）", role: .destructive) {
                Task { await dl.deleteAll() }
            }
        }
    }

    private func taskRow(_ t: YDDownloadTask) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if t.expected > 0, !t.failed {
                    ProgressView(value: Double(t.received), total: Double(t.expected)).tint(.cyan)
                }
                Text(t.expected > 0 && !t.failed ? "\(t.status) · \(YDDownload.sizeText(t.received)) / \(YDDownload.sizeText(t.expected))"
                                                 : (t.error ?? t.status))
                    .font(.system(size: 11)).foregroundStyle(t.failed ? .orange : .white.opacity(0.55)).lineLimit(2)
            }
            Spacer(minLength: 6)
            Button { Task { if t.canResume { await dl.resume(t.id) } else { await dl.pause(t.id) } } } label: {
                Image(systemName: t.canResume ? (t.failed ? "arrow.clockwise" : "play.fill") : "pause.fill")
                    .frame(width: 34, height: 34).liquidGlass(Circle(), interactive: true)
            }
            Button { Task { await dl.cancel(t.id) } } label: {
                Image(systemName: "xmark").frame(width: 34, height: 34).liquidGlass(Circle(), interactive: true)
            }
        }
        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
        .padding(.vertical, 6)
    }

    private func doneRow(_ item: YDDownloadedSong, group: YDDownloadGroup) -> some View {
        HStack(spacing: 10) {
            Button { play(group.songs.map(\.song), name: group.name, start: item.song) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    SongRow(song: item.song, playing: player.current?.id == item.song.id)
                    Text([item.quality, item.format.uppercased(), YDDownload.sizeText(item.bytes), item.note]
                        .filter { !$0.isEmpty && $0 != "—" }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 58).padding(.bottom, 4)
                }
            }
            .buttonStyle(.plain)
            Button { Task { await dl.delete(trackIDs: [item.id]) } } label: {
                Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func play(_ songs: [YDSong], name: String, start: YDSong? = nil) {
        guard !songs.isEmpty else { return }
        player.playList(songs, start: start.flatMap { s in songs.firstIndex { $0.id == s.id } } ?? 0, name: name)
        played()
    }
}
