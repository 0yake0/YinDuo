import Foundation

// 音多·切歌过渡的桥接：App 侧做过渡实测时要造几首本地合成音的「歌」进播放队列，
// YDSong 的逐成员构造器是模块内的，这里开一个公开入口。上游原版文件不动。
extension YDSong {
    /// 本地文件做的歌（实测 / 演示用）：provider 由调用方定，不走任何平台取源。
    public static func local(id: String, provider: String, title: String, artist: String,
                             duration: TimeInterval) -> YDSong {
        YDSong(id: id, provider: provider, trackID: id, title: title, artist: artist, album: "",
               coverURL: nil, duration: duration)
    }
}
