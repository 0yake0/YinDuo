import Foundation

/// 「登录才算源、退出清空痕迹」：五家同一个闸门、同一个退出函数，不给任何一家开特例。
extension YDAggCore {
    /// 统一闸门：已登录且开启才算存在——当音源、推荐、拉列表、搜索都先问它。
    public func isActive(_ p: String) -> Bool { platforms.contains(p) }

    /// 所有「退出登录」入口都走这里：先删账号 / 会话（logout），再把各模块里这家的缓存清掉。
    /// 重新登录后各模块按空缓存从零拉，不复用旧数据。离线下载不删（用户的文件）。
    public func signOutAndPurge(_ p: String) async throws {
        try await logout(p)
        YDAggPurge.shared.purge(p)
    }
}

@MainActor
public final class YDAggPurge {
    public static let shared = YDAggPurge()
    /// 每家被清过几次（单测 / 调试看）。
    public private(set) var purgedCount: [String: Int] = [:]
    private init() {}

    public func purge(_ p: String) {
        YDAggToday.shared.purgeTraces(p)
        YDAggModeStyles.shared.purgeTraces(p)
        YDAggMine.shared.purgeTraces(p)
        YDAggExplore.shared.purgeTraces(p)
        YDAggSearch.shared.purgeTraces(p)
        YDAggArtist.shared.purgeTraces(p)
        YDListeningModes.shared.purgeTraces(p)
        YDAggOffline.shared.purgeTraces(p)
        YDAggPurgeHooks.run(p)   // App 侧登记的缓存（秒开缓存）
        purgedCount[p, default: 0] += 1
    }
}
