import SwiftUI

/// 展开（非半折叠）时选专辑：点水底封面 → 半折叠那整块上半屏（LyricLid 折叠态 + 封面流）原样浮上来，
/// 直接进浏览态。手势、显示、播放、6 秒沉回全是半折叠那套；回到播放态就沉回水里。
struct FlatShelfPicker: View {
    @ObservedObject var player: SongPlayer
    let size: CGSize
    let font: String
    let templateID: String
    let lyricW: CGFloat
    let camera: CGRect?
    @Binding var shown: Bool

    @ObservedObject private var flowMode = FoldFlowMode.shared
    @State private var lid = LidState(open: true)
    @State private var rise: CGFloat = 0
    @State private var entered = false

    /// 面板可见高度：和半折叠一样半屏
    private var panelH: CGFloat { (size.height * 0.5).rounded() }
    /// 交给盖板的高度多出底下那条歌词位：这里不放歌词，那条落在面板外被裁掉，
    /// 半折叠那套排版就把整块面板都给专辑用（专辑变大），显示 / 手势代码一行不改
    private var foldH: CGFloat { panelH + LidGeometry.foldStripH }

    var body: some View {
        ZStack(alignment: .top) {
            // 下半屏空白处：点一下 = 不选了，沉回去
            Color.black.opacity(0.35 * rise)
                .contentShape(Rectangle())
                .onTapGesture { flowMode.exitBrowse() }
            LyricLid(player: player, state: $lid, size: size, font: font, templateID: templateID,
                     topInset: LidGeometry.systemTop, lyricW: lyricW, camera: camera,
                     foldH: foldH, forceFlow: true)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(Rectangle().size(width: size.width, height: panelH))
                .offset(y: -(1 - rise) * panelH * 0.6)
                .opacity(Double(rise))
        }
        .frame(width: size.width, height: size.height)
        .task {
            // 等折叠盖板把 stage 推上去再进浏览态
            for _ in 0..<40 where !flowMode.stage { try? await Task.sleep(for: .milliseconds(16)) }
            flowMode.enterBrowse(player: player)
            entered = true
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { rise = 1 }
        }
        .onChange(of: flowMode.phase) { _, p in
            guard entered, p == .playing else { return }
            withAnimation(.easeInOut(duration: 0.4)) { rise = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { shown = false }
        }
    }
}
