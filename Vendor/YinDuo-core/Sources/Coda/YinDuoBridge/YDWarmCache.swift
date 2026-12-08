import Foundation

// 音多·秒开缓存的桥接：App 侧把放过的歌落盘，下次启动从 json 还原队列。
// YDSong 的逐成员构造器是模块内的，这里开一个公开入口；上游原版文件不动。
extension YDSong {
    /// 从秒开缓存的 json 还原一首歌（字段原样，不走任何平台）。
    public static func restored(id: String, provider: String, trackID: String, title: String, artist: String,
                                album: String, coverURL: URL?, duration: TimeInterval) -> YDSong {
        YDSong(id: id, provider: provider, trackID: trackID, title: title, artist: artist, album: album,
               coverURL: coverURL, duration: duration)
    }
}

/// 退出登录清痕迹的外挂钩子：App 侧的缓存（如秒开缓存）在这里登记，`signOutAndPurge` 时一起清。
extension YDAggPurge {
    @MainActor public func addHook(_ hook: @escaping @MainActor (String) -> Void) {
        YDAggPurgeHooks.list.append(hook)
    }
}

@MainActor
enum YDAggPurgeHooks {
    static var list: [@MainActor (String) -> Void] = []
    static func run(_ p: String) { list.forEach { $0(p) } }
}
