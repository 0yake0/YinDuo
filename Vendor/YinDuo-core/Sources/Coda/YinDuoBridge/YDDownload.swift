// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo 下载桥接：复用上游 DownloadManager / OfflineStore / BackgroundDownloadTransport，
// 只换一个「官方普通文件」解析器——不接 CustomSourceDownload（LX 音源），加密格式（汽水 playAuth、mflac/mgg/kgm）不碰。
// 独立存储目录：上游 restore() 会清掉目录里不归它管的文件，不能和 DownloadManager.shared 共用。
import AVFoundation
import Combine
import Foundation
import Network

/// 一首歌的下载来源说明（列表里显示「汽水加密，已改用 QQ」/「无可用源」）。
public struct YDDownloadNote: Codable, Hashable, Sendable {
    public var origin: String        // 歌曲自己的平台
    public var platform: String      // 实际下载的平台，空 = 无可用源
    public var encrypted: Bool       // 自己平台是因为加密被跳过的
    public var quality: String = ""  // 实际拿到的档（AudioQuality.rawValue）
    public var text: String { YDDownload.noteText(origin: origin, platform: platform, encrypted: encrypted) }
}

/// 进行中的一条下载（给 App 列表用，不暴露上游类型）。
public struct YDDownloadTask: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let trackID: Int
    public let title: String
    public let artist: String
    public let status: String
    public let paused: Bool
    public let canResume: Bool
    public let failed: Bool
    public let error: String?
    public let received: Int64
    public let expected: Int64
}

/// 已下载的一首。
public struct YDDownloadedSong: Identifiable, Hashable, Sendable {
    public let id: Int          // trackID
    public let song: YDSong
    public let bytes: Int64
    public let quality: String  // 档名：标准 / 极高 / 无损 / Hi-Res
    public let format: String
    public let note: String
}

/// 已下载按歌单分组。
public struct YDDownloadGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let songs: [YDDownloadedSong]
    public var bytes: Int64 { songs.reduce(0) { $0 + $1.bytes } }
}

@MainActor
public final class YDDownload: ObservableObject {
    public static let shared = YDDownload()
    /// 下载音质上限可选项（AudioQuality.rawValue）。
    public nonisolated static let qualities = ["standard", "exhigh", "lossless", "hires"]
    public nonisolated static let qualityKey = "ydDownloadQuality"

    let root: URL
    let manager: DownloadManager
    private let store: OfflineStore
    private var monitor: NWPathMonitor?
    private var bag: Set<AnyCancellable> = []
    /// trackID → 来源说明，存 notes.json。
    @Published public private(set) var notes: [Int: YDDownloadNote] = [:]

    private init() {
        root = CodaPaths.applicationSupport.appendingPathComponent("YinDuoOffline", isDirectory: true)
        let downloads = root.appendingPathComponent("downloads", isDirectory: true)
        store = OfflineStore(directory: root, validateAudio: { url, descriptor in
            try await Task.detached(priority: .utility) { try YDDownload.validate(url: url, descriptor: descriptor) }.value
        })
        let metadata = OfflineMetadataStore(directory: root.appendingPathComponent("metadata"))
        let transport = BackgroundDownloadTransport(inbox: downloads.appendingPathComponent("inbox"),
                                                    backgroundIdentifier: CodaIdentity.namespace + ".yd-downloads")
        manager = DownloadManager(store: store, metadata: metadata, persistence: DownloadCatalogStore(directory: downloads),
                                  transport: transport,
                                  resolver: { track, level, scope in
                                      try await YDDownload.officialResource(track: track, level: level, scope: scope) },
                                  cachedTracks: { [] })
        notes = (try? JSONDecoder().decode([Int: YDDownloadNote].self,
                                           from: Data(contentsOf: root.appendingPathComponent("notes.json")))) ?? [:]
        manager.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        manager.progress.objectWillChange.throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let v = DownloadNetworkState(connected: path.status == .satisfied, expensive: path.isExpensive, constrained: path.isConstrained)
            Task { @MainActor in self?.manager.setNetwork(v) }
        }
        m.start(queue: DispatchQueue(label: "yd.download-network"))
        monitor = m
        Task { await manager.start() }
    }

    /// 下载完的整文件校验：同上游 OfflineAudioValidator（大小 + 逐帧解码 + 时长），
    /// 只多容忍一种情况——QQ 无损 flac 末帧后带几十字节杂数据，flac/ffmpeg 能解完全部采样，
    /// AVAudioFile 却在最后一个包报 eofErr；上游严格校验会把整首判坏（实测 5/5 首失败）。
    /// 末尾 ≤1 秒内读不出算完整，其余照旧判坏。
    nonisolated static func validate(url: URL, descriptor: OfflineAudioDescriptor) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size.map(Int64.init) == descriptor.byteCount else { throw OfflineAudioError.incomplete }
        do {
            let audio = try AVAudioFile(forReading: url)
            let rate = audio.processingFormat.sampleRate
            guard rate > 0, let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384) else {
                throw OfflineAudioError.invalidAudio
            }
            var frames: Int64 = 0
            while audio.framePosition < audio.length {
                let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), audio.length - audio.framePosition))
                do { try audio.read(into: buffer, frameCount: count) } catch {
                    guard tailTolerated(missing: audio.length - frames, sampleRate: rate) else { throw error }
                    break
                }
                guard buffer.frameLength > 0 else { break }
                frames += Int64(buffer.frameLength)
            }
            guard frames > 0, tailTolerated(missing: audio.length - frames, sampleRate: rate),
                  durationMatches(decoded: Double(frames) / rate, expected: descriptor.duration) else {
                NSLog("YDDL invalid track=%lld frames=%lld length=%lld rate=%.0f expected=%.1f", Int64(descriptor.identity.trackID), frames, audio.length, rate, descriptor.duration)
                throw OfflineAudioError.invalidAudio
            }
        } catch let e as OfflineAudioError { throw e } catch {
            NSLog("YDDL decode error track=%lld %@", Int64(descriptor.identity.trackID), String(describing: error))
            throw OfflineAudioError.invalidAudio
        }
    }

    /// App 回前台时调：补回被系统挂起的传输。
    public func resumeAfterForeground() { manager.resumeAfterForeground() }

    // MARK: 状态

    /// 核心 trackID：汽水按上游目录规则算（不用先登记）；其余四家 = song.trackID。
    public nonisolated static func trackID(_ song: YDSong) -> Int? {
        if song.provider == "qishui" {
            guard !song.trackID.isEmpty else { return nil }
            return PlatformMusicAPI.identifier(provider: .qishui, kind: "song", value: song.trackID)
        }
        return Int(song.trackID)
    }

    public func isDownloaded(_ song: YDSong) -> Bool {
        guard let id = Self.trackID(song) else { return false }
        return manager.isDownloaded(trackID: id)
    }

    /// 正在排队 / 下载中。
    public func isPending(_ song: YDSong) -> Bool {
        guard let id = Self.trackID(song) else { return false }
        return manager.pendingJobsByTrackID[id].map { $0.status.isInProgress } ?? false
    }

    public func note(_ song: YDSong) -> YDDownloadNote? { Self.trackID(song).flatMap { notes[$0] } }

    /// 本地文件（最高优先）：有就返回 URL，播放链直接用，断网也能放。
    public func localFile(_ song: YDSong) async -> URL? {
        guard let id = Self.trackID(song), manager.isDownloaded(trackID: id),
              let lease = try? await store.acquire(accountScope: DownloadManager.scope, trackID: id,
                                                   preferredQuality: AudioQuality.jymaster.rawValue) else { return nil }
        try? await store.release(lease)   // 只拿路径；删除时文件可直接清掉
        return lease.url
    }

    public var tasks: [YDDownloadTask] {
        manager.pendingJobs.map { job in
            let live = manager.progress.values[job.id]
            return YDDownloadTask(id: job.id, trackID: job.track.id, title: job.track.name,
                                  artist: job.track.artists.map(\.name).joined(separator: " / "),
                                  status: notes[job.track.id].flatMap { $0.platform.isEmpty ? $0.text : nil } ?? job.status.label,
                                  paused: job.status == .paused, canResume: job.status.canResume,
                                  failed: [.failed, .unavailable].contains(job.status),
                                  error: job.errorMessage, received: live?.received ?? job.receivedBytes,
                                  expected: max(live?.expected ?? 0, job.expectedBytes))
        }
    }

    /// 已下载：按歌单分组（单曲下载归「单曲」）；同一首只出现在它最早的那个歌单里。
    public var groups: [YDDownloadGroup] {
        let items: [Int: YDDownloadedSong] = Dictionary(manager.downloadedTracks.map { t in
            let best = t.assets.filter { !$0.retainedBy.isEmpty }
                .max { YDAggSource.tier($0.descriptor.identity.quality) < YDAggSource.tier($1.descriptor.identity.quality) }
            let q = best?.descriptor.identity.quality ?? ""
            let song = YDAggCore.shared.song(t.track)
            return (t.id, YDDownloadedSong(id: t.id, song: song, bytes: t.byteCount, quality: Self.qualityName(q),
                                            format: best?.descriptor.identity.format.rawValue ?? "",
                                            note: notes[t.id]?.text ?? ""))
        }, uniquingKeysWith: { a, _ in a })
        var used = Set<Int>(), out: [YDDownloadGroup] = []
        for c in manager.collections.sorted(by: { $0.savedAt > $1.savedAt }) {
            let songs = c.tracks.compactMap { t in used.contains(t.id) ? nil : items[t.id] }
            used.formUnion(songs.map(\.id))
            if !songs.isEmpty { out.append(.init(id: c.id, name: c.name, songs: songs)) }
        }
        let rest = items.values.filter { !used.contains($0.id) }.sorted { $0.song.title < $1.song.title }
        if !rest.isEmpty { out.append(.init(id: "single", name: "单曲", songs: rest)) }
        return out
    }

    public var totalBytes: Int64 { manager.downloadedTracks.reduce(0) { $0 + $1.byteCount } }
    public var downloadedCount: Int { manager.downloadedTracks.count }
    public var errorMessage: String? { manager.errorMessage }

    // MARK: 入队 / 管理

    /// 批量入队。quality = 音质上限（standard/exhigh/lossless/hires）。返回入队首数。
    @discardableResult
    public func enqueue(_ songs: [YDSong], collection: String?, name: String?, quality: String) async -> Int {
        let tracks = songs.compactMap(coreTrack)
        guard !tracks.isEmpty else { return 0 }
        let owner = collection.map { "list:" + $0 } ?? "single:\(tracks[0].id)"
        if collection == nil {
            for t in tracks {
                await manager.enqueue(tracks: [t], owner: "single:\(t.id)", name: nil, quality: quality, allowsMetered: true)
            }
        } else {
            // 只把这次选中的并入歌单分组（不让上游按「歌单全量」取消没选的）。
            let old = manager.collections.first { $0.id == owner }?.tracks ?? []
            let merged = old + tracks.filter { t in !old.contains { $0.id == t.id } }
            await manager.enqueue(tracks: merged, owner: owner, name: name, quality: quality, allowsMetered: true)
        }
        return tracks.count
    }

    public func pause(_ id: UUID) async { await manager.pause(id) }
    public func resume(_ id: UUID) async { await manager.resume(id, allowsMetered: true) }
    public func cancel(_ id: UUID) async { await manager.cancel(id) }
    public func pauseAll() async { await manager.pauseAll() }
    public func resumeAll() async { await manager.resumeAll(allowsMetered: true) }

    public func delete(trackIDs: Set<Int>) async {
        await manager.deleteLocalAudio(trackIDs: trackIDs)
        for id in trackIDs { notes[id] = nil }
        saveNotes()
        await manager.refreshLibrary()
    }

    /// 全部清掉：下载文件、记录、来源说明。
    public func deleteAll() async {
        await manager.cancelAll()
        await manager.deleteLocalAudio(trackIDs: Set(manager.downloadedTracks.map(\.id)))
        notes = [:]; saveNotes()
        await manager.refreshLibrary()
    }

    func record(_ trackID: Int, _ note: YDDownloadNote) {
        notes[trackID] = note; saveNotes()
    }

    private func saveNotes() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(notes).write(to: root.appendingPathComponent("notes.json"))
    }

    /// YDSong → 核心 Track：四家从 YDPlatforms 取；汽水按上游目录登记一份（同 YDAggMine）。
    private func coreTrack(_ song: YDSong) -> Track? {
        if let t = YDAggCore.shared.track(song) { return t }
        guard song.provider == "qishui", !song.trackID.isEmpty else { return nil }
        let item = ProviderSong(id: PlatformMusicAPI.identifier(provider: .qishui, kind: "song", value: song.trackID),
                                name: song.title, artists: song.artist, album: song.album, coverURL: song.coverURL,
                                duration: song.duration, source: .qishui, qishui: QishuiTrackReference(trackID: song.trackID))
        return try? PlatformMusicAPI.shared.register(item)
    }

    // MARK: 解析器：官方接口的普通文件

    nonisolated static func officialResource(track: Track, level: String, scope: String) async throws -> OfflineAudioResource {
        guard track.id != 0, track.duration > 0 else { throw OfflineAudioError.unavailable }
        let origin = track.provider.rawValue
        var encrypted = false
        let song = await MainActor.run { YDAggCore.shared.song(track) }
        for platform in await candidates(origin) {
            if platform == "qishui" { if platform == origin { encrypted = true }; continue }   // 汽水只给加密文件
            guard let target = try? await target(song, on: platform),
                  let raw = await cappedURL(target, platform, cap: level), let url = URL(string: raw) else { continue }
            guard let probe = try? await CustomUnblockSource.downloadProbe(url) else { continue }
            guard let format = CustomSourceDownload.format(header: probe.header) else {
                if platform == origin { encrypted = true }   // 不是 mp3/flac/m4a 头 = 加密格式，不碰
                continue
            }
            let served = CustomSourceDownload.servedQuality(header: probe.header, format: format,
                                                            byteCount: probe.byteCount, duration: target.duration)
                ?? AudioQuality(rawValue: level) ?? .exhigh
            let identity = OfflineAudioIdentity(accountScope: scope, trackID: track.id, source: CustomSourceDownload.source,
                                                quality: served.rawValue, format: format, contentMD5: "")
            let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: probe.byteCount, duration: target.duration)
            try descriptor.validate()
            await MainActor.run {
                YDDownload.shared.record(track.id, .init(origin: origin, platform: platform, encrypted: encrypted, quality: served.rawValue))
            }
            return OfflineAudioResource(descriptor: descriptor, url: url)
        }
        await MainActor.run { YDDownload.shared.record(track.id, .init(origin: origin, platform: "", encrypted: encrypted)) }
        throw UnblockMiss.noStream(noteText(origin: origin, platform: "", encrypted: encrypted))
    }

    /// 本平台优先，其余按聚合顺序（已登录 + 开启）。
    private static func candidates(_ origin: String) async -> [String] {
        let others = await MainActor.run { YDAggCore.shared.platforms }
        return [origin] + others.filter { $0 != origin }
    }

    /// 同一首在 platform 上的核心 Track（自己平台直接用；别家走聚合④的严格匹配）。
    private static func target(_ song: YDSong, on platform: String) async throws -> Track {
        try await MainActor.run { () -> Task<Track, Error> in
            Task { @MainActor in
                let hit = try await YDAggSource.shared.match(song, on: platform)
                guard let t = YDAggCore.shared.track(hit) else { throw MusicProviderError.missingTrack }
                return t
            }
        }.value
    }

    /// 官方接口按音质上限要地址（各家自带降档，返回实际给到的）。试听片段不要。
    private static func cappedURL(_ track: Track, _ platform: String, cap: String) async -> String? {
        let wanted = AudioQuality(rawValue: cap) ?? .lossless
        do {
            switch platform {
            case "netease":
                let client = UnblockSessionPool.shared.neteaseClient()
                for level in levels(atMost: wanted) {
                    let data = try await client.eapi("/song/enhance/player/url/v1", ["ids": "[\(track.id)]", "level": level.rawValue, "encodeType": "flac"])
                    guard let s = try client.decoded(NeteaseAPI.SongURLResponse.self, from: data).data.first(where: { $0.id == track.id }),
                          s.code == nil || s.code == 200, s.freeTrialInfo == nil, let u = s.url, !u.isEmpty else { continue }
                    return u
                }
                return nil
            case "qq":
                guard let ps = track.platformSong, let mid = ps.qqMid else { return nil }
                let answer = try await UnblockSessionPool.shared.qqAPI().playback(songmid: mid, mediaMid: ps.qqMediaMid,
                                                                                    quality: ProviderAudioQuality(rawValue: wanted.rawValue) ?? .lossless)
                return answer.result?.url
            case "kugou":
                guard let ps = track.platformSong else { return nil }
                let answer = try await UnblockSessionPool.shared.kugouAPI().playback(song: ps, quality: ProviderAudioQuality(rawValue: wanted.rawValue) ?? .lossless)
                return answer.result?.url
            case "bodian":
                guard let ref = track.platformSong?.bodian else { return nil }
                let api = BodianMusicAPI(persistsSession: false)
                if let c = UnblockSessionPool.shared.credentials(for: .bodian) { try api.restore(c) }
                return try await api.playback(ref, quality: wanted).url
            default:
                return nil
            }
        } catch { return nil }
    }

    // MARK: 纯函数（scripts/test-download.sh 抽出来单测，别依赖别的类型）

    /// 列表里的来源说明：空 = 用的就是自己平台。
    nonisolated static func noteText(origin: String, platform: String, encrypted: Bool) -> String {
        let names = ["qishui": "汽水", "netease": "网易云", "qq": "QQ", "kugou": "酷狗", "bodian": "波点"]
        if platform.isEmpty { return "无可用源" }
        if platform == origin { return "" }
        let from = names[origin] ?? origin, to = names[platform] ?? platform
        return encrypted ? "该平台加密，已改用\(to)" : "\(from)无可下载文件，已改用\(to)"
    }

    /// 音质上限 → 从高到低逐档要（不超过上限）。
    nonisolated static func levelNames(atMost cap: String) -> [String] {
        let all = ["hires", "lossless", "exhigh", "standard"]
        guard let i = all.firstIndex(of: cap) else { return Array(all.dropFirst()) }
        return Array(all[i...])
    }

    /// 校验：末尾读不出的帧 ≤ 1 秒算完整（QQ flac 尾部杂数据）。
    nonisolated static func tailTolerated(missing: Int64, sampleRate: Double) -> Bool {
        missing >= 0 && Double(missing) <= sampleRate
    }

    /// 校验：解出时长与官方时长差 ≤ max(2 秒, 3%)，同上游。
    nonisolated static func durationMatches(decoded: Double, expected: Double) -> Bool {
        abs(decoded - expected) <= max(2, expected * 0.03)
    }

    /// 档名（设置页 / 列表显示）。
    public nonisolated static func qualityName(_ raw: String) -> String {
        switch raw {
        case "standard": "标准"
        case "higher": "较高"
        case "exhigh": "极高"
        case "lossless": "无损"
        case "hires", "jyeffect", "sky", "jymaster": "Hi-Res"
        default: "—"
        }
    }

    /// 预计大小（字节）：按音质上限的典型码率 × 时长。
    public nonisolated static func estimatedBytes(duration: TimeInterval, quality: String) -> Int64 {
        let kbps: Double = ["standard": 128, "higher": 192, "exhigh": 320, "lossless": 900, "hires": 2_000][quality] ?? 320
        return Int64(max(0, duration) * kbps * 1000 / 8)
    }

    /// 字节 → 「12.3 MB」「1.2 GB」。
    public nonisolated static func sizeText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
    }
    // MARK: 纯函数 end

    private nonisolated static func levels(atMost cap: AudioQuality) -> [AudioQuality] {
        levelNames(atMost: cap.rawValue).compactMap(AudioQuality.init(rawValue:))
    }
}
