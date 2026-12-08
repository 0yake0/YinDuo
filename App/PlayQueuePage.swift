import CodaCore
import SwiftUI

// 待播清单：设置（我的 → 外观设置）顶上「播放 · 待播清单」进来，在面板里左推进入、右滑 / ‹ 返回。
// 内容 = SongPlayer.queue / index：点一首直接跳过去放；左滑删（正在放的那首不能删）；「排序」后拖动把手调顺序；
// 「清空后面的」只留到正在放的这首（推荐流也停掉自动续）。规则在 PlayQueue.swift（有单测）。
// 排序中整个面板的拖动手势让开（`editing` 绑定回 MusicDock），免得拖歌时把面板拉下来。

/// 设置页里的入口行（嵌在 PondPickerForm 第一节）。
struct PlayQueueEntryRow: View {
    @ObservedObject var player: SongPlayer
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet.below.rectangle").foregroundStyle(.cyan).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("待播清单").foregroundStyle(.primary)
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(player.hasQueue ? "\(player.queue.count) 首" : "空").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playQueueEntry")
    }

    private var summary: String {
        guard let cur = player.current else { return "还没有在放的歌" }
        let left = max(0, player.queue.count - player.index - 1)
        return "正在放「\(cur.title)」 · 后面还有 \(left) 首"
    }
}

struct PlayQueuePage: View {
    @ObservedObject var player: SongPlayer
    @Binding var editing: Bool
    @State private var confirmClear = false
    @ObservedObject private var offline = YDAggOffline.shared   // 置灰 / 改用（探测定论后由 settle 发布，不盯整张探测表）

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if player.queue.isEmpty {
                empty
            } else {
                ScrollViewReader { proxy in
                    List {
                        Section {
                            ForEach(Array(player.queue.enumerated()), id: \.element.id) { i, s in
                                row(i, s)
                            }
                            .onMove(perform: editing ? { player.moveQueue(fromOffsets: $0, toOffset: $1) } : nil)
                        } footer: {
                            Text(footer).font(.footnote).foregroundStyle(.white.opacity(0.5)).padding(.top, 8)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, .constant(editing ? .active : .inactive))
                    .onAppear {
                        guard let id = player.current?.id else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .onDisappear { editing = false }
        .confirmationDialog("清空正在放的这首后面的 \(upcoming) 首？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空后面的", role: .destructive) { withAnimation(.snappy) { player.clearUpcoming() } }
        } message: {
            Text(player.isFeed ? "推荐流也会停，放完这首不再自动续歌。" : "正在放的这首不受影响。")
        }
    }

    private var upcoming: Int { max(0, player.queue.count - player.index - 1) }

    private var toolbar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.sourceName.isEmpty ? "当前队列" : "来自「\(player.sourceName)」")
                    .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text("共 \(player.queue.count) 首 · 后面还有 \(upcoming) 首")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 6)
            pill(editing ? "完成" : "排序", icon: editing ? "checkmark" : "arrow.up.arrow.down", tint: editing ? .cyan : nil) {
                withAnimation(.snappy) { editing.toggle() }
            }
            .disabled(player.queue.count < 2)
            .accessibilityIdentifier("playQueueSort")
            pill("清空后面的", icon: "text.badge.minus", tint: nil) { confirmClear = true }
                .disabled(upcoming == 0)
                .accessibilityIdentifier("playQueueClear")
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func pill(_ title: String, icon: String, tint: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 32)
                .liquidGlass(Capsule(), interactive: true, tint: tint?.opacity(0.35))
        }
        .buttonStyle(.plain)
    }

    private func row(_ i: Int, _ s: YDSong) -> some View {
        let current = i == player.index
        return Button {
            if !current { player.jump(to: i) }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if current {
                        Image(systemName: "waveform").foregroundStyle(.cyan)
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    } else {
                        Text("\(i + 1)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(i < player.index ? 0.3 : 0.5))
                    }
                }
                .frame(width: 24)
                CoverThumb(url: s.coverURL, size: 42)
                    .opacity(i < player.index ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).font(.system(size: 15, weight: current ? .bold : .semibold)).lineLimit(1)
                        .foregroundStyle(current ? .cyan : .white.opacity(i < player.index ? 0.55 : 1))
                    Text(current ? "正在播放 · \(s.artist)" : s.artist)
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    AggOfflineNote(state: offline.state(s))   // 待播里本家已退出的：改用哪家 / 置灰原因
                }
                Spacer(minLength: 6)
                PlatformDots(lit: [Platform(rawValue: s.provider) ?? .qishui])
            }
            .padding(.vertical, 5)
            .opacity(offline.state(s).isGrey && !current ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(current ? Color.cyan.opacity(0.14) : Color.clear)
        .listRowSeparatorTint(.white.opacity(0.08))
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !current {
                Button(role: .destructive) { withAnimation(.snappy) { player.removeFromQueue(at: i) } } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .accessibilityIdentifier("playQueueRow.\(i)")
    }

    private var footer: String {
        var parts = ["点一首直接跳过去放；左滑删除（正在放的不能删）；点「排序」后拖右边把手调整顺序。",
                     "在任何歌曲列表里长按一首 →「下一首播放」，它就排到正在放的这首后面。"]
        if player.isFeed { parts.append("现在放的是推荐流，放到最后几首会自动往后续歌；「清空后面的」会停掉自动续。") }
        return parts.joined(separator: "\n")
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list").font(.system(size: 34)).foregroundStyle(.cyan)
            Text("待播清单是空的").font(.headline)
            Text("去今天 / 搜索 / 歌手里点一首开始放，或者长按一首选「下一首播放」。")
                .font(.footnote).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
