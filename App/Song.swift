import AVFoundation
import CodaCore
import Combine
import CoreText
import MediaPlayer
import UIKit
import Foundation

/// 一行带时间轴的歌词。`end` = 下一条时间戳（含空行），即这一行"唱完"的时刻。
struct LyricLine: Identifiable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    /// 汽水给的逐字时间轴（有就按它点亮，和汽水 App 唱到哪亮到哪一致）；空 = 只有整句时间，按时长均分
    var words: [LyricWord] = []
    /// 这一句的翻译（没有 = nil）
    var translation: String?

    /// 唱到哪：0…1（按字数算，跟 KaraokeText 的遮罩宽度对应）
    func progress(at t: Double) -> Double {
        guard !words.isEmpty else {
            return min(max((t - start) / max(0.6, (end - start) * 0.92), 0), 1)
        }
        var sung = 0.0, total = 0.0
        for w in words {
            let n = Double(w.text.count)
            total += n
            if t >= w.start + w.dur { sung += n } else if t > w.start { sung += n * (t - w.start) / max(w.dur, 0.01) }
        }
        return total > 0 ? min(1, sung / total) : 0
    }
}

struct LyricWord {
    let start: Double
    let dur: Double
    let text: String
}

/// 逐字歌词（YRC）：每行 `[行起ms,行长ms](字起ms,字长ms,0)字…`，毫秒都是绝对时间。
enum YRC {
    static func parse(_ src: String) -> [LyricLine] {
        let head = try! NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#)
        let word = try! NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)([^(]*)"#)
        var rows: [(Double, Double, [LyricWord])] = []
        for raw in src.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let ns = line as NSString
            guard let h = head.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let ls = (Double(ns.substring(with: h.range(at: 1))) ?? 0) / 1000
            let ld = (Double(ns.substring(with: h.range(at: 2))) ?? 0) / 1000
            let ws = word.matches(in: line, range: NSRange(location: h.range.length, length: ns.length - h.range.length)).map {
                LyricWord(start: (Double(ns.substring(with: $0.range(at: 1))) ?? 0) / 1000,
                          dur: (Double(ns.substring(with: $0.range(at: 2))) ?? 0) / 1000,
                          text: ns.substring(with: $0.range(at: 3)))
            }
            let text = ws.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            rows.append((ls, ld, ws))
        }
        rows.sort { $0.0 < $1.0 }
        var out: [LyricLine] = []
        for (i, r) in rows.enumerated() {
            let sungOut = max(r.0 + r.1, r.2.last.map { $0.start + $0.dur } ?? r.0)
            // 最后一个字唱完就落水；下一句紧接着开唱的话最晚在它开唱时让位
            var end = sungOut + 0.12
            if i + 1 < rows.count { end = min(end, max(r.0 + 0.3, rows[i + 1].0)) }
            out.append(LyricLine(id: out.count, start: r.0, end: end,
                                 text: r.2.map(\.text).joined().trimmingCharacters(in: .whitespaces), words: r.2))
        }
        return out
    }
}

enum LRC {
    static func parse(_ src: String, duration: Double) -> [LyricLine] {
        var stamps: [(Double, String)] = []
        // 一行可以有多个时间戳（副歌复用）：[00:12.30][01:40.10]歌词；[offset:+300] 整体偏移（毫秒，正数 = 提前）
        let stampRE = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:[.:]\d+)?)\]"#)
        var offset = 0.0
        if let m = src.range(of: #"\[offset:\s*([+-]?\d+)\s*\]"#, options: .regularExpression) {
            offset = (Double(src[m].filter { "+-0123456789".contains($0) }) ?? 0) / 1000
        }
        for raw in src.split(whereSeparator: \.isNewline) {
            var rest = String(raw).trimmingCharacters(in: .whitespaces)
            var times: [Double] = []
            // 行首连续的时间戳逐个剥掉（每轮都是新 String，索引只在自己身上用）
            while let m = stampRE.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)),
                  m.range.location == 0,
                  let mm = Range(m.range(at: 1), in: rest), let ss = Range(m.range(at: 2), in: rest),
                  let whole = Range(m.range, in: rest) {
                let sec = Double(rest[ss].replacingOccurrences(of: ":", with: ".")) ?? 0
                times.append((Double(rest[mm]) ?? 0) * 60 + sec - offset)
                rest = String(rest[whole.upperBound...])
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { stamps.append((max(0, t), text)) }
        }
        stamps.sort { $0.0 < $1.0 }
        var out: [LyricLine] = []
        for (i, s) in stamps.enumerated() where !s.1.isEmpty {
            var end = i + 1 < stamps.count ? stamps[i + 1].0 : min(duration, s.0 + 6)
            // 下一句开唱前 1.2 秒这一行就开始坠落让位，下一句才能提前到位（不等唱完一半才换）
            if let next = stamps[(i + 1)...].first(where: { !$0.1.isEmpty }) {
                end = min(end, max(s.0 + 0.8, next.0 - 1.2))
            }
            out.append(LyricLine(id: out.count, start: s.0, end: end, text: s.1))
        }
        return out
    }
}

/// 翻译对行：翻译是 LRC（时间戳已由核心对到原句上），每行挂到开唱时间最接近的原句上（±0.6 秒内）。
enum LyricTranslation {
    static func attach(_ translation: String, to lines: [LyricLine]) -> [LyricLine] {
        let rows = LRC.parse(translation, duration: .greatestFiniteMagnitude)
        guard !rows.isEmpty, !lines.isEmpty else { return lines }
        var out = lines
        for row in rows {
            guard let k = out.indices.min(by: { abs(out[$0].start - row.start) < abs(out[$1].start - row.start) }),
                  abs(out[k].start - row.start) <= 0.6, out[k].translation == nil else { continue }
            out[k].translation = row.text
        }
        return out
    }
}

/// 播放器：本地 mp3 / 汽水音乐 + LRC + 播放队列。音量包络喂给鱼池做水面轻颤。
@MainActor
final class SongPlayer: NSObject, ObservableObject {
    @Published private(set) var title: String
    @Published private(set) var artist: String
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var cover: URL?
    @Published private(set) var isPlaying = false
    /// App 在前台（进后台 = 只放音频，所有画面动画停）
    @Published var onScreen = true
    /// 画面要不要动：在放歌 且 App 在前台
    var animating: Bool { isPlaying && onScreen }
    /// 正在取音源时显示的提示（nil = 空闲）。
    @Published private(set) var loadingText: String?
    @Published private(set) var errorText: String?
    /// 播放队列（汽水推荐流 / 搜索结果）；空 = 只放内置那首。
    @Published private(set) var queue: [YDSong] = []
    @Published private(set) var index = 0
    @Published private(set) var sourceName = ""
    /// 当前歌曲详情（作词作曲 / 计数 / 是否喜欢 / 分享链接），汽水歌才有。
    @Published private(set) var info: YDTrackInfo?
    /// 当前音频文件的实际音质。
    @Published private(set) var qualityLabel = ""
    /// 从歌词里读到的作词 / 作曲（平台详情没给时兜底）。
    @Published private(set) var lyricCredits = (lyricist: "", composer: "")
    @Published var liked = false
    /// 当前这首账号能拿到的档位（含沉浸环绕声等音效档）。
    @Published private(set) var gears: [YDGear] = []
    private var pendingSeek: Double?
    /// 当前装进播放器的是哪首（换音质重取同一首时不清空档位 / 详情，面板不闪）。
    private var loadedID: String?
    /// 换音质重取同一首中（面板里的档位列表保持不动）。
    @Published private(set) var reloading = false
    private var player: EffectPlayer?
    private let engine = EffectPlayer()
    /// 选中的汽水音效（"" = 关；intelligent / 360_all / bass_enhance …），同一时间只开一个。
    @Published var effectKey = UserDefaults.standard.string(forKey: "qishuiFX") ?? "" { didSet { UserDefaults.standard.set(effectKey, forKey: "qishuiFX"); applyEffects() } }
    /// 外放增强（扬声器播放时生效）。
    @Published var speakerBoost = UserDefaults.standard.bool(forKey: "speakerFX") { didSet { UserDefaults.standard.set(speakerBoost, forKey: "speakerFX"); applyEffects() } }
    /// 当前是不是扬声器外放。
    @Published private(set) var onSpeaker = true
    /// 汽水下发的全部音效 / 当前这首歌单独调校的智能音效。
    @Published private(set) var effectCatalog: YDEffectCatalog?
    @Published private(set) var smartEffect: YDAudioEffect?
    /// 用户均衡器（10 段 dB）与预设名。
    @Published var eqGains: [Float] = (UserDefaults.standard.array(forKey: "eqGains") as? [Float]) ?? EQPreset.flat.gains { didSet { UserDefaults.standard.set(eqGains, forKey: "eqGains"); engine.applyUserEQ(eqGains) } }
    @Published var eqPreset: String = UserDefaults.standard.string(forKey: "eqPreset") ?? EQPreset.flat.rawValue { didSet { UserDefaults.standard.set(eqPreset, forKey: "eqPreset") } }
    private var level: Float = 0
    private var feed: YDFeedCursor?
    /// 推荐流换代计数：playFeed / playList 换来源时 +1，用来丢掉旧流迟到的结果。
    private var feedGen = 0
    private var feedLoadingGen = -1
    private var feedLoading = false
    private var prepared: [String: Task<NowSong, Error>] = [:]
    private var playTask: Task<Void, Never>?
    /// 连续放不了几首（装上一首就清零）。到 YDAggPlayability.maxFailStreak 就停下说明，不再一首首往下跳。
    private var failStreak = 0
    /// 一首因「平台已退出、别家没有」放不了时，往后一起查几首。
    private static let lookAhead = 8
    /// 一闪而过的说明（如「汽水未登录，已改用 QQ」），底栏副标题显示几秒。
    @Published private(set) var noticeText: String?
    private var platformWatch: AnyCancellable?
    /// 当前装进播放器的那份音频（秒开缓存放够 10 秒时从它复制）。
    private var loadedNow: NowSong?
    /// 这首已经交给秒开缓存了（同一首只记一次）。
    private var warmRememberedID: String?
    /// 秒开起播的这一轮：推荐流拉失败（没登录 / 断网）不报错，只放缓存里的。
    private var feedQuiet = false
    /// 冷启动只起一首：其余缓存留作「推荐没拉到」时的兜底。
    private var warmBackup: [YDSong] = []
    /// 已经补进队列的兜底歌 id：之后推荐流到了要插在它们前面，保证下一首是推荐。
    private var warmBackupIDs: Set<String> = []

    override init() {
        self.title = "融合推荐"
        self.artist = "正在准备…"
        super.init()
        platformWatch = YDAggCore.shared.$platforms.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.platformsChanged() } }
        engine.onFinish = { [weak self] in self?.songFinished() }
        engine.applyUserEQ(eqGains)
        updateRoute()
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateRoute() }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        // 后台 / 锁屏：来电、闹钟、Siri 打断后自动接着放；拔耳机暂停（跟系统音乐一致）。
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            Task { @MainActor in self?.interrupted(type, resume: opts.contains(.shouldResume)) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { Task { @MainActor in self?.pause() } }
        }
        // 音频硬件变了（接蓝牙 / 采样率变）引擎会被系统停掉：重启并接着放。
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineReconfigured() }
        }
        NowPlaying.setup(self)
        startCrossfadeWatch()
    }

    private var resumeAfterInterruption = false
    private func interrupted(_ type: AVAudioSession.InterruptionType?, resume: Bool) {
        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            isPlaying = false
            NowPlaying.update(self)
        case .ended:
            if resume && resumeAfterInterruption { play() }
            resumeAfterInterruption = false
        default: break
        }
    }

    private func engineReconfigured() {
        guard isPlaying else { return }
        play()
    }

    /// 进 App 自动放融合推荐（已登录才放；没登录等扫码完成再放）。
    /// 秒开：队列空、秒开缓存里有歌 → **随机起一首**立刻出声，不等联网；
    /// 同时后台拉汽水推荐流，拉到的接在它后面 —— **下一首就是推荐的歌**。
    /// 推荐没拉到（汽水没登录 / 断网）才把其余缓存歌补到队尾，不报错。
    func startFusionIfIdle() {
        if !hasQueue {
            if let pick = WarmCache.shared.startPick() {
                failStreak = 0
                feed = nil
                feedGen &+= 1
                feedScene = nil; feedStarting = false
                feedQuiet = true
                queue = [pick]
                sourceName = "上次听的"
                warmBackup = WarmCache.shared.startBackup(excluding: pick.id)
                warmBackupIDs = []
                jump(to: 0)
                if YDAggCore.shared.isActive("qishui") { playFeed(YDQishui.defaultScene, append: true) }
                else { fillWarmBackup() }
                return
            }
        } else if feedQuiet, feed == nil, !feedStarting, YDAggCore.shared.isActive("qishui") {
            // 秒开在放缓存时汽水才登录好：推荐流接到队尾
            playFeed(YDQishui.defaultScene, append: true)
            return
        }
        guard !hasQueue, YDAggCore.shared.isActive("qishui") else { return }   // 统一闸门
        playFeed(YDQishui.defaultScene)
    }

    /// 推荐流没拉到时补位：把剩下的缓存歌接到队尾，别让 App 放完一首就哑了。
    /// 之后推荐流真的到了会插在这些兜底歌前面（见 `extendFeed`），所以下一首仍然是推荐。
    private func fillWarmBackup() {
        guard !warmBackup.isEmpty else { return }
        let have = Set(queue.map(\.id))
        let add = warmBackup.filter { !have.contains($0.id) }
        warmBackup = []
        guard !add.isEmpty else { return }
        warmBackupIDs.formUnion(add.map(\.id))
        queue += add
    }

    /// 换歌：装新音频与歌词。fade > 0 = 旧歌渐出、新歌渐入（切歌过渡，见 CrossfadeCore.swift）；0 = 硬切。
    func load(_ song: NowSong, autoplay: Bool = true, fade: Double = 0) {
        player = (try? engine.load(song.audio, fade: fade)) != nil ? engine : nil
        loadedNow = player != nil ? song : nil
        naturalPending = false
        title = song.title
        artist = song.artist
        cover = song.coverURL
        let wordLines = YRC.parse(song.words)
        lines = LyricTranslation.attach(song.translation,
                                        to: wordLines.isEmpty ? LRC.parse(song.lrc, duration: player?.duration ?? 300) : wordLines)
        lyricCredits = Self.credits(in: song.lrc)
        qualityLabel = AudioFileQuality.label(song.audio)
        if let t = pendingSeek { player?.seek(t); pendingSeek = nil }
        isPlaying = false
        if autoplay { play() }
        NowPlaying.update(self)
    }

    // MARK: 队列

    var hasQueue: Bool { !queue.isEmpty }
    var current: YDSong? { queue.indices.contains(index) ? queue[index] : nil }
    var isCurrentTrackLoaded: Bool { current.map { $0.id == loadedID } ?? false }

    /// 放一组歌（搜索结果），从 start 开始；不续推荐。
    /// 本家已退出、别家也没有的歌（YDAggOffline 判死）不进队列；点的那首本身判死就不放，给一句原因。
    func playList(_ songs: [YDSong], start: Int, name: String) {
        let offline = YDAggOffline.shared
        let states = songs.map(offline.state)
        guard let kept = YDAggPlayability.keepInQueue(states, start: start) else {
            if songs.indices.contains(start) {
                errorText = "「\(songs[start].title)」放不了：\(states[start].note ?? "没有可用音源")"
            }
            return
        }
        failStreak = 0
        feed = nil
        feedGen &+= 1
        feedScene = nil; feedStarting = false
        feedQuiet = false
        queue = kept.indices.map { songs[$0] }
        sourceName = name
        warmBackup = []; warmBackupIDs = []
        jump(to: kept.start)
    }

    /// 当前在放的汽水推荐流场景（听歌模式 / 默认推荐）；放歌单、搜索结果时为 nil。
    /// 底栏模式名、鱼池染色跟它走。
    @Published private(set) var feedScene: YDScene?

    /// 汽水推荐流：先拉一批，播完自动续。
    /// append = 追加模式（秒开后台续推荐）：不清队列、不跳歌，拉到的接到队尾；拉不到不报错。
    func playFeed(_ scene: YDScene, append: Bool = false) {
        if append, !YDAggCore.shared.isActive("qishui") { return }   // 秒开追加：汽水没登录就只放缓存的，不提示
        guard YDAggCore.shared.isActive("qishui") else { notice("汽水未登录，推荐流不可用"); return }   // 统一闸门
        // 启动时 onAppear 与「汽水登录态就绪」会各触发一次：同一场景正在拉第一批就别再开一条，
        // 否则第二条撞上第一条的在途请求直接空手返回报「没给推荐」，第一条拿到歌又因代号过期不起播。
        if feedScene == scene, queue.isEmpty, feedStarting { return }
        if append {
            if feedScene == scene, feed != nil || feedStarting { return }
            feedStarting = true
            feed = YDQishui.shared.startFeed(scene)
            feedGen &+= 1
            feedScene = scene
            feedQuiet = true
            let gen = feedGen
            Task {
                await extendFeed()
                while feedLoading, feedLoadingGen == gen { try? await Task.sleep(nanoseconds: 100_000_000) }
                if gen == feedGen { feedStarting = false }
                guard gen == feedGen else { return }
                prefetchAhead()
            }
            return
        }
        feedQuiet = false
        feedStarting = true
        feed = YDQishui.shared.startFeed(scene)
        feedGen &+= 1
        feedScene = scene
        queue = []
        sourceName = scene.title
        warmBackup = []; warmBackupIDs = []
        loadingText = "正在拉取「\(scene.title)」…"
        errorText = nil
        let gen = feedGen
        Task {
            await extendFeed()
            while feedLoading, feedLoadingGen == gen { try? await Task.sleep(nanoseconds: 100_000_000) }   // 同代在途请求：等它落地
            if gen == feedGen { feedStarting = false }
            guard gen == feedGen else { return }   // 拉取途中换了别的来源：不抢播
            if queue.isEmpty { loadingText = nil; errorText = errorText ?? "汽水没给推荐，换个场景试试" } else { jump(to: 0) }
        }
    }

    /// 切到第 i 首。transition：手动（默认，短渐变防爆音）/ 自然播完提前起的交叉淡化（秒）/ 上一首已经放完（不用渐）。
    func jump(to i: Int, transition: SongTransition = .manual) {
        guard queue.indices.contains(i) else { return }
        index = i
        let song = queue[i]
        let sameTrack = loadedID == song.id
        playTask?.cancel()
        if case .natural = transition {} else { naturalPending = false }   // 手动打断了还没装上的自然交叉
        var fade: Double
        var natural = false
        switch transition {
        case .manual: fade = crossfade.manualSeconds
        case .natural(let sec): fade = sec; natural = true
        case .ended: fade = 0
        }
        // 自然交叉：旧歌接着放，等新歌装上再一起淡；手动：旧歌马上开始短渐出（下一首没取好也不会一下掐断）
        if !natural {
            if fade > 0 { player?.fadeOutForSwitch(fade) } else { player?.pause() }
            isPlaying = false
        }
        NotificationCenter.default.post(name: Self.transitionNotification, object: self,
                                        userInfo: ["seconds": fade, "natural": natural])
        let off = YDAggOffline.shared.offReason(song)
        loadingText = off.map { "「\(song.title)」\($0)，正在找别家…" } ?? "正在取「\(song.title)」…"
        errorText = nil
        playTask = Task {
            do {
                let now = try await prepare(song).value
                guard !Task.isCancelled, current?.id == song.id else { return }
                loadingText = nil
                failStreak = 0
                if let off, let p = AggPlayback.shared.using[song.id]?.platform, p != song.provider {
                    notice("\(off)，已改用\(AggSourceText.short(p))")
                }
                if natural {
                    // 装上这一刻按旧歌真实剩余再对一次，渐出正好在文件结尾收完（多扣一个渲染块）
                    fade = min(fade, max(0.05, (player?.renderedRemaining ?? fade) - 0.03))
                    load(now, autoplay: isPlaying, fade: isPlaying ? fade : 0)   // 起交叉那一刻用户按了暂停：装上不自动放
                } else {
                    load(now, fade: fade)
                }
                loadedID = song.id
                warmRememberedID = nil
                reloading = false
                prefetchAhead()
                if !sameTrack { info = nil; liked = false; gears = []; smartEffect = nil }
                applyEffects()
                // 汽水音效目录（通用音效）对所有平台的本地文件都生效。
                if effectCatalog == nil, YDAggCore.shared.isActive("qishui") { Task { if let c = await YDQishui.shared.effectCatalog() { effectCatalog = c; applyEffects() } } }
                // 以下是汽水专属：按曲智能音效、档位、歌曲详情。其他平台跳过。
                guard song.provider == "qishui", YDAggCore.shared.isActive("qishui") else { return }   // 汽水退出后不再拉详情 / 档位
                Task { let fx = await YDQishui.shared.intelligentEffect(trackID: song.trackID); if current?.id == song.id { smartEffect = fx; applyEffects() } }
                Task { let g = (try? await YDQishui.shared.gears(trackID: song.trackID)) ?? []; if current?.id == song.id { gears = g } }
                if sameTrack, info != nil { return }
                let detail = await YDQishui.shared.trackInfo(song)
                if current?.id == song.id, !sameTrack || info == nil { info = detail; liked = detail.liked }
            } catch is CancellationError {
            } catch {
                reloading = false
                guard current?.id == song.id else { return }
                prepared[song.id] = nil
                readyIDs.remove(song.id)
                loadingText = nil
                failStreak += 1
                // 跳过已判死的（退出平台后别家也没有），连续失败到上限就停（之前一首首跳个不停）。
                let offline = YDAggOffline.shared
                let why = error.localizedDescription
                if error is YDAggUnavailable {
                    // 本家退出、别家也没有：先把后面几首一起查清，判死的一次跳过。
                    errorText = "「\(song.title)」放不了：\(why)，正在查后面几首…"
                    await offline.settleAll(Array(queue.dropFirst(index + 1).prefix(Self.lookAhead)))
                    guard !Task.isCancelled, current?.id == song.id else { return }
                }
                let snapshot = queue, at = index
                let decision = YDAggPlayability.afterFailure(at: at, count: snapshot.count, streak: failStreak) {
                    if case .blocked = offline.state(snapshot[$0]) { return true } else { return false }
                }
                switch decision {
                case .next(let j):
                    let skipped = j - at - 1
                    errorText = "「\(song.title)」放不了：\(why)，" + (skipped > 0 ? "跳过 \(skipped) 首同样放不了的，" : "") + "放下一首"
                    try? await Task.sleep(for: .seconds(1.5))
                    if current?.id == song.id { jump(to: j) }
                case .stop:
                    errorText = "连续 \(failStreak) 首放不了，已停下：\(why)"
                    failStreak = 0
                case .end:
                    if feed != nil {
                        errorText = "「\(song.title)」放不了：\(why)，跳下一首"
                        try? await Task.sleep(for: .seconds(1.5))
                        if current?.id == song.id { advance() }
                    } else {
                        errorText = "「\(song.title)」放不了：\(why)。后面没有能放的了"
                    }
                }
            }
        }
        if feed != nil, queue.count - i <= 3 { Task { await extendFeed() } }
    }

    /// 选汽水档位（空 = 自动），重取当前这首接着放。
    func selectGear(_ key: String) {
        UserDefaults.standard.set(key, forKey: "qishuiGear")
        reloadCurrentQuality()
    }

    /// 换音质后重取当前这首，接着原来的位置放。
    func reloadCurrentQuality() {
        guard let song = current else { return }
        prepared.values.forEach { $0.cancel() }
        prepared = [:]
        readyIDs = []
        pendingSeek = currentTime
        reloading = true
        WarmCache.shared.skipOnce(song.id)   // 换音质要真去取新档，不拿秒开缓存里的旧文件
        jump(to: index)
        _ = song
    }

    /// 点爱心：先改界面，失败再改回来。
    func toggleLike() {
        guard let song = current else { return }
        let target = !liked
        liked = target
        if var i = info { i.likeCount += target ? 1 : -1; i.liked = target; info = i }
        Task {
            do {
                try await AggPlayback.shared.like(song, liked: target)   // 聚合④：同步到所有已登录平台
            }
            catch {
                guard current?.id == song.id else { return }
                liked = !target
                if var i = info { i.likeCount -= target ? 1 : -1; i.liked = !target; info = i }
                errorText = "收藏失败：\(error.localizedDescription)"
            }
        }
    }

    /// 歌词开头常带「作词：X」「作曲：Y」。
    static func credits(in lrc: String) -> (lyricist: String, composer: String) {
        var lyricist = "", composer = ""
        for raw in lrc.split(separator: "\n").prefix(15) {
            let text = raw.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let parts = text.split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces), value = parts[1].trimmingCharacters(in: .whitespaces)
            if lyricist.isEmpty, ["作词", "词", "填词"].contains(key) { lyricist = value }
            if composer.isEmpty, ["作曲", "曲"].contains(key) { composer = value }
            if ["词曲", "作词作曲"].contains(key) { lyricist = value; composer = value }
        }
        return (lyricist, composer)
    }

    // MARK: 待播清单：规则在 PlayQueue.swift 的 PlayQueueEdit（纯函数，有单测）

    /// 正在放汽水推荐流（放到末尾几首会自动续）。
    var isFeed: Bool { feed != nil }

    /// 插到当前这首后面（别处已有就挪过来，队列里不出重复）。正在放的就是它 = 不动。队列空着就直接开放。返回给用户看的一句话。
    @discardableResult
    func playNext(_ song: YDSong) -> String {
        if current?.id == song.id { return "「\(song.title)」正在播放" }
        let empty = !hasQueue || !queue.indices.contains(index)
        let next = PlayQueueEdit.playNext(song, in: .init(items: queue, index: index))
        queue = next.items
        index = next.index
        if empty {
            feed = nil
            sourceName = "待播清单"
            jump(to: 0)
            return "开始播放「\(song.title)」"
        }
        prefetchAhead()
        return "「\(song.title)」下一首播放"
    }

    /// 左滑删掉一首（正在放的那首不能删）。
    func removeFromQueue(at i: Int) {
        guard let next = PlayQueueEdit.remove(at: i, in: .init(items: queue, index: index)) else { return }
        queue = next.items
        index = next.index
        prefetchAhead()
    }

    /// 拖动排序；正在放的那首跟着挪，不打断播放。
    func moveQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        let next = PlayQueueEdit.move(Array(source), to: destination, in: .init(items: queue, index: index))
        queue = next.items
        index = next.index
        prefetchAhead()
    }

    /// 清空当前这首后面的（推荐流也停，不再自动续）。
    func clearUpcoming() {
        let next = PlayQueueEdit.clearAfter(.init(items: queue, index: index))
        queue = next.items
        index = next.index
        feed = nil
        prefetchAhead()
    }

    func nextSong() {
        failStreak = 0
        advance()
    }

    private func advance() {
        guard hasQueue else { nextLine(); return }
        if index + 1 < queue.count { jump(to: index + 1) }
        else if feed != nil { Task { await extendFeed(); if index + 1 < queue.count { jump(to: index + 1) } } }
    }

    /// 平台登录 / 退出 / 开关一变：
    /// - 灭掉的平台不再当音源：已预取的、手动指定的、正在用它的都作废，下一首重新选源；
    /// - 汽水退了：汽水推荐流（融合推荐 / 听歌模式 / 今日汽水推荐）停止续歌，已在队列里的照常走（改用别家或置灰）。
    private func platformsChanged() {
        let lit = YDAggCore.shared.platforms
        let agg = AggPlayback.shared
        agg.dropUnlit(lit)
        for (id, t) in prepared where id != current?.id && !readyIDs.contains(id) {   // 已取好的是本地文件，照放
            let song = queue.first { $0.id == id }
            if song.map({ !YDAggPlayability.usable($0.provider, lit: lit, aggregate: YDAggCore.allPlatforms) }) ?? true {
                t.cancel(); prepared[id] = nil
            }
        }
        // 正在取的这首走的是刚灭掉的平台：重新选源，别等它失败再跳。
        if let song = current, !isCurrentTrackLoaded, loadingText != nil,
           !YDAggPlayability.usable(song.provider, lit: lit, aggregate: YDAggCore.allPlatforms) {
            prepared[song.id]?.cancel(); prepared[song.id] = nil
            jump(to: index)
        }
        pruneQueueAfterLogout()
        failStreak = 0
        if feed != nil, !lit.contains("qishui") {
            feed = nil
            feedGen &+= 1
            feedScene = nil
            notice(YDAggOffline.shared.offReasonFor("qishui").map { "\($0)，推荐流已停" } ?? "推荐流已停")
        }
        prefetchAhead()
    }

    /// 退出清痕迹：别家也没有的移出队列，正在放的不打断；其余播放时自动换到亮着的平台。
    private func pruneQueueAfterLogout() {
        guard !queue.isEmpty else { return }
        let off = YDAggOffline.shared
        let states = queue.map { off.state($0) }
        let r = YDAggPlayability.pruneQueue(states, current: index)
        guard r.indices.count != queue.count else { return }
        queue = r.indices.map { queue[$0] }
        index = r.current
    }

    /// 底栏副标题临时说明几秒。
    private func notice(_ text: String) {
        noticeText = text
        Task { try? await Task.sleep(for: .seconds(4)); if noticeText == text { noticeText = nil } }
    }

    /// strict：播放键下滑 = 明确要上一首，不走「放过 5 秒先回到开头」。
    func previousSong(strict: Bool = false) {
        guard hasQueue else { previousLine(); return }
        if index == 0 || (!strict && currentTime > 5) { seek(0) } else { jump(to: index - 1) }
    }

    /// 封面流浏览时预取的那几首（光标那首 + 左右各一首）
    private var browseWarm: Set<String> = []

    /// 封面流浏览：光标停在哪首就先把它和左右各一首取好（选源 + 下整首），往水里一拉直接放。
    /// 光标挪走了，旧的那几首（不在正常预取范围里的）取消，不占带宽。
    func warmBrowse(around i: Int) {
        guard queue.indices.contains(i) else { return }
        var ids: Set<String> = []
        for j in [i, i + 1, i - 1] where queue.indices.contains(j) && j != index {
            ids.insert(queue[j].id)
            _ = prepare(queue[j])
        }
        let keep = Set(queue[max(0, index - 1)...min(queue.count - 1, index + 2)].map(\.id))
        for id in browseWarm.subtracting(ids).subtracting(keep) where id != current?.id {
            prepared[id]?.cancel(); prepared[id] = nil; readyIDs.remove(id)
        }
        browseWarm = ids
    }

    /// 预取后面两首（汽水取源要整首下载+解密，提前做好切歌就快）。
    private func prefetchAhead() {
        for j in index + 1...index + 2 where queue.indices.contains(j) { _ = prepare(queue[j]) }
        let keep = Set(queue[max(0, index - 1)...min(queue.count - 1, index + 2)].map(\.id)).union(browseWarm)
        for (k, t) in prepared where !keep.contains(k) { t.cancel(); prepared[k] = nil; readyIDs.remove(k) }
    }

    private func prepare(_ song: YDSong) -> Task<NowSong, Error> {
        if let t = prepared[song.id] { return t }
        if song.provider == "demo", let t = FoldFlowDemo.prepare(song) { prepared[song.id] = t; return t }
        let t = Task { try await AggPlayback.load(song) }   // 聚合④：音质优先选源，放不了换下一家（关 aggUI 回 PlatformSources）
        prepared[song.id] = t
        // 取好了记一笔：自然切歌只在下一首已经到手时才提前起（没到手就等这首放完走老路）
        Task { [weak self] in
            if (try? await t.value) != nil, let self, self.prepared[song.id] == t { self.readyIDs.insert(song.id) }
        }
        return t
    }

    private var feedStarting = false
    private func extendFeed() async {
        guard let cursor = feed, cursor.hasMore, YDAggCore.shared.isActive("qishui") else { return }
        // 换了推荐流（切听歌模式）后，旧流还在路上的那批作废，新流不用等它。
        if feedLoading, feedLoadingGen == feedGen { return }
        let gen = feedGen
        feedLoading = true
        feedLoadingGen = gen
        defer { if feedLoadingGen == gen { feedLoading = false } }
        do {
            let (songs, next) = try await YDQishui.shared.nextFeed(cursor, excluding: Set(queue.map(\.trackID)))
            guard gen == feedGen else { return }
            feed = next
            let fresh = Set(WarmRules.appendDistinct(queue.map(\.id), songs.map(\.id)))
            let add = songs.filter { fresh.contains($0.id) }   // 追加模式下队列里已有缓存歌，不重复
            guard !add.isEmpty else { fillWarmBackup(); return }   // 推荐给了空批：别让队列停在只有一首缓存上
            // 冷启动时前面可能已经补了兜底缓存歌：推荐要插在它们前面，兜底不能挡住推荐。
            if let at = WarmRules.feedInsertIndex(queue.map(\.id), current: index, backup: warmBackupIDs) {
                queue.insert(contentsOf: add, at: at)
            } else {
                queue += add
            }
        } catch {
            guard gen == feedGen else { return }
            // 秒开这一轮拉不到推荐：把剩下的缓存歌补上；正常播放时仍然报错给用户。
            if feedQuiet { fillWarmBackup() } else { errorText = "推荐拉取失败：\(error.localizedDescription)" }
        }
    }

    private func songFinished() {
        guard !naturalPending else { return }     // 已经提前起了下一首（交叉淡化），旧歌的结束不算数；isPlaying 留着，装上接着放
        isPlaying = false
        if hasQueue { advanceAfterEnd(.ended) } else { player?.seek(0); NowPlaying.update(self) }
    }

    // MARK: 切歌过渡

    enum SongTransition { case manual, natural(Double), ended }
    /// 每次切歌发一条（userInfo: seconds 渐变秒数、natural 是否自然交叉），给切歌水声等跟着走。
    static let transitionNotification = Notification.Name("SongPlayer.transition")
    /// 设置 → 播放 →「切歌过渡」（CrossfadeChoice.storageKey），每次切歌现读。
    private var crossfade: CrossfadeChoice { CrossfadeChoice.current() }
    /// 已取好、能立刻装上的歌（prepare 完成）。
    private var readyIDs: Set<String> = []
    /// 已经为自然交叉起了下一首、还没装上。
    private var naturalPending = false
    private var crossfadeTimer: Timer?

    /// 播完（或提前交叉）后往下走：队列里有下一首就切，推荐流到底先续一批。
    private func advanceAfterEnd(_ t: SongTransition) {
        if index + 1 < queue.count { jump(to: index + 1, transition: t) }
        else if feed != nil { Task { await extendFeed(); if index + 1 < queue.count { jump(to: index + 1, transition: .ended) } } }
    }

    /// 秒开缓存：这首放够 10 秒就交给 WarmCache 原样复制一份（离线下载的、缓存来的由规则挡掉）。
    private func warmTick() {
        guard isPlaying, isCurrentTrackLoaded, let song = current, warmRememberedID != song.id,
              let now = loadedNow, let player, player.currentTime >= WarmRules.minPlayed else { return }
        warmRememberedID = song.id
        let platform = AggPlayback.shared.using[song.id]?.platform ?? song.provider
        WarmCache.shared.remember(song, now: now, platform: platform, played: player.currentTime)
    }

    /// 每 0.1 秒看一眼：这首快放完、下一首已取好、没在睡眠淡出 → 提前起下一首交叉淡化。
    private func startCrossfadeWatch() {
        crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.crossfadeTick() }
        }
        crossfadeTimer?.tolerance = 0.05   // 允许系统合并唤醒（判定只需 0.1s 级精度）
    }

    private func crossfadeTick() {
        warmTick()
        guard isPlaying, !naturalPending, let player, hasQueue, isCurrentTrackLoaded,
              index + 1 < queue.count else { return }
        let next = queue[index + 1]
        guard let sec = CrossfadePlan.naturalStart(remaining: player.renderedRemaining, songDuration: player.duration,
                                                   seconds: crossfade.naturalSeconds, nextReady: readyIDs.contains(next.id),
                                                   sleepFading: fadeGain < 0.999) else { return }
        naturalPending = true
        jump(to: index + 1, transition: .natural(sec))
    }

    /// 当前档位能不能叠加音效（汽水规则：全景声 / 录音室音质不叠加）。
    var effectsAllowed: Bool {
        let gear = UserDefaults.standard.string(forKey: "qishuiGear") ?? ""
        return gear.isEmpty || YDGear.effectCompatible.contains(gear)
    }

    /// 实际生效的音效：智能音效优先用这首歌单独调校的参数，没有就用通用版。
    var activeEffect: YDAudioEffect? {
        guard effectsAllowed, !effectKey.isEmpty else { return nil }
        if effectKey == "intelligent", let smartEffect { return smartEffect }
        return effectCatalog?.preset(effectKey)?.effect
    }

    /// 选音效；当前档位不支持音效时先退回自动档。
    func selectEffect(_ key: String) {
        effectKey = effectKey == key ? "" : key
        if !effectKey.isEmpty, !effectsAllowed { selectGear("") }
    }

    private func updateRoute() {
        engine.refreshOutputDelay()
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        onSpeaker = outputs.contains { $0.portType == .builtInSpeaker }
        applyEffects()
    }

    /// 汽水同一时间只挂一套音效配置：选了音效就只跑音效；没选音效、外放时才跑「外放增强」。
    /// （之前两套叠着跑，360 环绕 + 外放增强一起压高频又切低频，声音发闷发薄。）
    private func applyEffects() {
        let fx = activeEffect
        engine.applySmart(fx)
        engine.applySpeaker(fx == nil && speakerBoost && onSpeaker ? effectCatalog?.speaker : nil)
    }

    func applyPreset(_ p: EQPreset) {
        eqPreset = p.rawValue
        eqGains = p.gains
    }

    var currentTime: Double { player?.currentTime ?? 0 }
    var duration: Double { player?.duration ?? 1 }
    /// 这首还剩几秒（睡眠「放完这首」用）。
    var songRemaining: Double { max(0, duration - currentTime) }
    /// 睡眠淡出音量（不改用户音量、不进均衡器链路，只乘在播放节点上）。
    var fadeGain: Float {
        get { engine.fadeGain }
        set { engine.fadeGain = newValue }
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        isPlaying = player.isPlaying
        NowPlaying.update(self)
    }

    func play() { player?.play(); isPlaying = player?.isPlaying ?? false; NowPlaying.update(self) }
    func pause() { player?.pause(); isPlaying = false; NowPlaying.update(self) }

    func seek(_ t: Double) {
        player?.seek(max(0, min(t, duration - 0.5)))
        NowPlaying.update(self)
    }

    /// 跳到下一句（开唱前 0.8 秒，给字飞进来的时间）。
    func nextLine() {
        let t = currentTime
        if let l = lines.first(where: { $0.start > t + 0.9 }) { seek(l.start - 0.8) }
    }

    func previousLine() {
        let t = currentTime
        if let l = lines.last(where: { $0.start < t - 1.5 }) { seek(l.start - 0.8) } else { seek(0) }
    }

    /// 0…1 平滑音量能量（每帧调用）。
    func energy() -> Float {
        guard let player, player.isPlaying else { level *= 0.9; return level }
        let db = 20 * log10(max(player.rms, 0.00001))
        let e = max(0, min(1, (db + 32) / 30))
        level += (e - level) * (e > level ? 0.35 : 0.08)
        return level
    }
}

enum AppFonts {
    static let brush = "MaShanZheng-Regular"
    static let round = "ZCOOLXiaoWei-Regular"

    static func register() {
        for name in ["MaShanZheng-Regular", "ZCOOLXiaoWei-Regular"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

/// 锁屏 / 控制中心的播放信息和按钮。
@MainActor
enum NowPlaying {
    static func setup(_ player: SongPlayer) {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak player] _ in player?.play(); return .success }
        c.pauseCommand.addTarget { [weak player] _ in player?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak player] _ in player?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak player] _ in player?.nextSong(); return .success }
        c.previousTrackCommand.addTarget { [weak player] _ in player?.previousSong(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak player] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player?.seek(e.positionTime); return .success
        }
    }

    static func update(_ p: SongPlayer) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: p.title,
            MPMediaItemPropertyArtist: p.artist,
            MPMediaItemPropertyPlaybackDuration: p.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: p.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: p.isPlaying ? 1.0 : 0.0,
        ]
        if let u = p.cover, let img = UIImage(contentsOfFile: u.path) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
