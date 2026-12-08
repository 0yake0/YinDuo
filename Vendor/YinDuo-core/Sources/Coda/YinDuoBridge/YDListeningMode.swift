// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 汽水「听歌模式」。
// 全部复用上游：模式列表 = `QishuiMusicAPI.listeningScenes()`（/luna/pc/feed/mode），
// 卡片 = `ListeningModeCard`（情绪配色云 + 汽水图标），配色 = `ListeningModeMood`，
// 连续推歌 = `YDQishui.startFeed / nextFeed`（/luna/pc/feed/song-tab 带 scene_mode_id）。上游原文件不改。
import Combine
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 今天页那一行听歌模式卡片的数据：先给上次缓存的，再后台刷新。汽水没登录时为空。
@MainActor
public final class YDListeningModes: ObservableObject {
    public static let shared = YDListeningModes()

    /// 按汽水下发顺序；去掉「默认推荐」（那是融合推荐本身，不算模式）。
    @Published public private(set) var modes: [YDScene] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: String?

    private var loadedFor: String?
    private var loadedAt: Date?
    private var bag: Set<AnyCancellable> = []

    private init() {
        // 换号 / 退出登录：清掉上一位的模式，下次 load 重新拉。
        YDQishui.shared.$isLoggedIn.sink { [weak self] on in
            Task { @MainActor in
                guard let self else { return }
                if !on { self.modes = []; self.loadedFor = nil; self.error = nil }
            }
        }.store(in: &bag)
    }

    /// force = 下拉刷新；否则 15 分钟内同一账号不重复请求。
    public func load(force: Bool = false) async {
        let api = QishuiMusicAPI.shared
        guard YDAggCore.shared.isActive("qishui"), api.isLoggedIn else { modes = []; return }   // 统一闸门
        let user = api.userID
        if loadedFor != user {
            modes = Self.visible(QishuiSceneCache.load(userID: user)).map { YDScene(scene: $0) }
        }
        if !force, loadedFor == user, let at = loadedAt, Date().timeIntervalSince(at) < 900, !modes.isEmpty { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await api.listeningScenes()
            guard api.userID == user else { return }
            QishuiSceneCache.save(fresh, userID: user)
            modes = Self.visible(fresh).map { YDScene(scene: $0) }
            loadedFor = user
            loadedAt = Date()
            error = nil
        } catch {
            if modes.isEmpty { self.error = "听歌模式没拉到：\(error.localizedDescription)" }
        }
    }

    nonisolated static func visible(_ scenes: [QishuiListeningScene]) -> [QishuiListeningScene] {
        scenes.filter { $0.id != QishuiListeningScene.defaultRecommendation.id }
    }
}

// MARK: - 模式 → 配色 / 卡片

extension YDScene {
    /// 汽水的模式 key（\"fresh\" / \"scene_mode_rain\" …），配色和图标按它取。
    public var mode: String { scene.mode }
}

public enum YDListeningModeStyle {
    /// 上游四色：主色 / 浅色 / 深色 / 第二色调。
    @MainActor public static func palette(_ mode: String) -> [Color] { ListeningModeMood(mode: mode).palette }

    /// 主色（底栏色点、鱼池染色用）。
    @MainActor public static func main(_ mode: String) -> Color { palette(mode).first ?? .cyan }

    /// 主色的 0…1 RGB（给鱼池着色器）。
    @MainActor public static func mainRGB(_ mode: String) -> SIMD3<Float> {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(main(mode)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Float(r), Float(g), Float(b)]
        #else
        return [0, 0.7, 0.8]
        #endif
    }

    public static let cardSide = ListeningModeCard.side
    public static let cardCornerRadius = ListeningModeCard.cornerRadius
}

/// 上游听歌模式方卡（情绪配色云 + 汽水图标 + 名字），状态：空闲 / 拉取中 / 正在放。
public struct YDListeningModeCard: View {
    public enum Phase: Equatable { case idle, loading, current(isPlaying: Bool) }

    let scene: YDScene
    let state: Phase
    let action: () -> Void

    public init(scene: YDScene, state: Phase, action: @escaping () -> Void) {
        self.scene = scene
        self.state = state
        self.action = action
    }

    public var body: some View {
        ListeningModeCard(title: scene.title, mode: scene.mode, icon: icon, status: status, action: action)
    }

    private var status: ListeningModeCard.Status {
        switch state {
        case .idle: .idle
        case .loading: .loading
        case .current(let playing): .current(isPlaying: playing)
        }
    }

    private var icon: Image {
        #if os(macOS)
        Image(systemName: "music.note")
        #else
        ListeningModeIcons.image(for: scene.mode)
        #endif
    }
}

extension YDListeningModes {
    /// 退出清痕迹：听歌模式只来自汽水，汽水退了就清空。
    func purgeTraces(_ p: String) {
        guard p == "qishui" else { return }
        modes = []; error = nil; loadedFor = nil; loadedAt = nil
        Self.dropSceneCache()
    }

    /// 上游 QishuiSceneCache 按账号存在 UserDefaults（key `qishui.scenes.v1.<userID>`）；退出后整组删掉，重登从零拉。
    static func dropSceneCache(_ defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("qishui.scenes.v1.") {
            defaults.removeObject(forKey: key)
        }
    }
}
