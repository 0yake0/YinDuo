import Foundation

/// 汽水按账号下发的某一档音频（标准 … 无损 / 录音室音质 / 全景声）。
public struct YDGear: Sendable, Identifiable, Equatable {
    public var id: String { key }
    /// 汽水原始档名：medium / higher / highest / lossless / hi_res / spatial …
    public let key: String
    public let codec: String
    public let bitrate: Int
    public let size: Int
    public let sampleRate: Int

    public var title: String {
        switch key {
        case "medium": return "标准音质"
        case "higher": return "较高音质"
        case "highest": return "极高音质"
        case "lossless": return "无损音质"
        case "hi_res": return "录音室音质"
        case "spatial": return "全景声"
        case "jyeffect": return "高清臻音"
        case "jymaster": return "超清母带"
        default: return key
        }
    }

    public var subtitle: String {
        switch key {
        case "spatial": return "无损全面升级，沉浸式空间环绕音感"
        case "hi_res": return "还原录音室效果，更通透纯净"
        case "lossless": return "真无损，官方出品，原汁原味"
        default: return ""
        }
    }

    /// SVIP 档（汽水界面上带「超清 AUDIO」标的那几档）。
    public var isPremium: Bool { ["lossless", "hi_res", "spatial", "jyeffect", "jymaster"].contains(key) }

    /// 能叠加音效的档位（汽水同规则：全景声 / 录音室音质不叠加音效）。
    public static let effectCompatible: Set<String> = ["medium", "higher", "highest", "lossless"]
}

/// 汽水的一个音效（智能音效 / 360 环绕 Pro / 超重低音 …）。
public struct YDEffectPreset: Sendable, Identifiable, Equatable {
    public var id: String { key }
    public let key: String
    public let effect: YDAudioEffect

    public var title: String { Self.names[key]?.0 ?? key }
    public var subtitle: String { Self.names[key]?.1 ?? "" }

    static let names: [String: (String, String)] = [
        "intelligent": ("智能音效", "跟随曲风智能适配"),
        "360_all": ("360 环绕 Pro", "多角度超大声场体验"),
        "bass_enhance": ("超重低音", "澎湃低音带来更多震撼"),
        "voice_clean": ("清澈人声", "更具穿透力的人声体验"),
        "voice_clean_v2": ("清澈人声", "更具穿透力的人声体验"),
        "stereo_enhance": ("3D 音效", "足不出户享受现场"),
        "hifi_live": ("HIFI 现场", "亲临最 high 音乐现场"),
        "vibrant_electronic": ("动感电音", "独具一格电子音乐风格"),
        "rock": ("摇滚音效", "再现饱含激情音乐节奏"),
        "vinyl": ("复古黑胶", "老唱片的温暖质感"),
    ]
}

/// 汽水下发的全部音效（settings 里的 audio_effect + 可见顺序）。
public struct YDEffectCatalog: Sendable {
    /// 面板上按顺序展示的音效。
    public let visible: [YDEffectPreset]
    /// 外放增强（扬声器播放时叠加）。
    public let speaker: YDAudioEffect?

    public func preset(_ key: String) -> YDEffectPreset? { visible.first { $0.key == key } }
}

extension YDQishui {
    private static let gearAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    private func trackPlayer(trackID: String) async throws -> [String: Any] {
        let body = try await QishuiMusicAPI.shared.signedPCPost(path: "/luna/pc/track_v2", payload: [
            "track_id": trackID, "media_type": "track", "queue_type": "favorite_track_playlist", "scene_name": "library"
        ])
        return body["track_player"] as? [String: Any] ?? [:]
    }

    /// 汽水下发的全部音效参数（settings v3 → audio_effect）。失败返回 nil。
    public func effectCatalog() async -> YDEffectCatalog? {
        guard let body = try? await QishuiMusicAPI.shared.signedPCRequest(path: "/service/settings/v3/", parameters: ["caller_name": "luna_pc"]) else { return nil }
        let data = body["data"] as? [String: Any]
        let settings = (data?["settings"] as? [String: Any]) ?? data ?? body
        guard let raw = settings["audio_effect"] as? [String: Any] else { return nil }
        func parse(_ key: String) -> YDAudioEffect? {
            guard let text = raw[key] as? String,
                  let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
            var fx = YDAudioEffect(json)
            fx?.json = text
            return fx
        }
        let server = settings["luna_pc_common_server_params"] as? [String: Any]
        let order = ((server?["audio_effect"] as? [String: Any])?["visible"] as? [String])
            ?? ["intelligent", "360_all", "bass_enhance", "voice_clean", "stereo_enhance", "hifi_live", "vibrant_electronic", "rock", "vinyl"]
        let visible = order.compactMap { key in parse(key).map { YDEffectPreset(key: key, effect: $0) } }
        return YDEffectCatalog(visible: visible, speaker: parse("speaker"))
    }

    /// 汽水给这首歌单独调校的「智能音效」。没有就返回 nil（调用方用通用智能音效兜底）。
    public func intelligentEffect(trackID: String) async -> YDAudioEffect? {
        guard let player = try? await trackPlayer(trackID: trackID),
              let effects = player["audio_effects"] as? [String: Any],
              let link = (effects["intelligent"] as? String).flatMap(URL.init(string:)), link.scheme == "https",
              let (data, _) = try? await URLSession.shared.data(from: link),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var fx = YDAudioEffect(json)
        fx?.json = String(data: data, encoding: .utf8)
        return fx
    }

    private func gearEntries(trackID: String) async throws -> [(gear: YDGear, url: URL, auth: String)] {
        let player = try await trackPlayer(trackID: trackID)
        var model: Any? = player["video_model"]
        for _ in 0..<3 { if let t = model as? String { model = try? JSONSerialization.jsonObject(with: Data(t.utf8), options: .fragmentsAllowed) } }
        let list = ((model as? [String: Any])?["video_list"] as? [[String: Any]]) ?? []
        func num(_ a: Any?) -> Int { (a as? NSNumber)?.intValue ?? Int("\(a ?? "")") ?? 0 }
        return list.compactMap { entry in
            let meta = entry["video_meta"] as? [String: Any] ?? [:]
            let enc = entry["encrypt_info"] as? [String: Any] ?? [:]
            let key = (meta["quality"] as? String) ?? (entry["gear_des_key"] as? String) ?? ""
            guard !key.isEmpty, let url = [entry["main_url"], entry["backup_url"]].compactMap({ ($0 as? String).flatMap(URL.init(string:)) }).first(where: { $0.scheme == "https" })
            else { return nil }
            let auth = (enc["spade_a"] as? String) ?? (enc["play_auth"] as? String) ?? ""
            return (YDGear(key: key, codec: (meta["codec_type"] as? String) ?? "", bitrate: num(meta["real_bitrate"] ?? meta["bitrate"]),
                           size: num(meta["size"]), sampleRate: num(meta["audio_sample_rate"])), url, auth)
        }
    }

    /// 账号对这首歌能拿到的全部档位，从高到低。
    public func gears(trackID: String) async throws -> [YDGear] {
        let order = ["spatial", "jymaster", "hi_res", "jyeffect", "lossless", "highest", "higher", "medium"]
        return try await gearEntries(trackID: trackID).map(\.gear)
            .sorted { (order.firstIndex(of: $0.key) ?? 99) < (order.firstIndex(of: $1.key) ?? 99) }
    }

    /// 取指定档位的音频（下载 + 解密到本地缓存），返回本地文件。
    public func playableFile(trackID: String, gear: String) async throws -> URL {
        guard let hit = try await gearEntries(trackID: trackID).first(where: { $0.gear.key == gear }) else { throw YDError.unavailable }
        let dir = QishuiAudio.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("yd-\(trackID)-\(gear)-\(hit.gear.size)").appendingPathExtension("m4a")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        let download = try await QishuiMusicAPI.downloadMedia(hit.url, expectedSize: hit.gear.size,
                                                              session: QishuiMusicAPI.shared.session, agent: Self.gearAgent)
        defer { try? FileManager.default.removeItem(at: download) }
        if hit.auth.isEmpty {
            try FileManager.default.moveItem(at: download, to: dest)
        } else {
            let key = try QishuiAudio.key(from: hit.auth)
            try QishuiAudio.decryptFile(download, to: dest, key: key)
        }
        return dest
    }
}

/// 汽水音效链（libbyteaudio）解析结果，交给播放器按节点还原。
public struct YDAudioEffect: Sendable, Equatable {
    public struct Band: Sendable, Equatable {
        public enum Kind: String, Sendable { case peaking, lowShelf, highShelf, lowPass, highPass }
        public let kind: Kind
        public let frequency: Float
        public let q: Float
        public let gain: Float
    }
    public struct Echo: Sendable, Equatable {
        /// 毫秒
        public let delays: [Float]
        public let gains: [Float]
    }
    public struct Rotate: Sendable, Equatable {
        /// 转一圈的秒数
        public let period: Float
        /// 两耳最大时间差（毫秒）
        public let maxDelayMS: Float
    }

    /// 汽水下发的原始音效 JSON（交给汽水音效内核 QishuiTuner 原样执行）。
    public var json: String?
    public var preGain: Float = 0
    public var bands: [Band] = []
    /// FIR 系数（动感电音用），空 = 无。
    public var fir: [Float] = []
    /// 侧声道放大倍数，1 = 不变。
    public var stereoWidth: Float = 1
    public var rotate: Rotate?
    public var echo: Echo?
    /// 混响湿声 0…1 与 RT60 秒。
    public var reverbWet: Float = 0
    public var reverbRT60: Float = 0
    public var drcEnabled = false
    public var drcThreshold: Float = 0
    public var drcRatio: Float = 1
    public var drcAttackMS: Float = 20
    public var drcReleaseMS: Float = 200
    /// 压缩之后（限幅之前）的增益合计。
    public var postGain: Float = 0

    public init() {}

    public init?(_ json: [String: Any]) {
        guard let chain = (json["chains"] as? [[String: Any]])?.first,
              let nodes = chain["nodes"] as? [[String: Any]] else { return nil }
        func f(_ a: Any?) -> Float { (a as? NSNumber)?.floatValue ?? Float("\(a ?? "")") ?? 0 }
        var afterEQ = false
        var touched = false
        for node in nodes where (node["enable"] as? Bool) ?? true {
            touched = true
            switch node["type"] as? String {
            case "gain":
                if afterEQ { postGain += f(node["gain_db"]) } else { preGain += f(node["gain_db"]) }
            case "equalizer":
                afterEQ = true
                let presets = node["presets"] as? [[String: Any]] ?? []
                let chosen = presets.first { ($0["name"] as? String) == (node["use_preset"] as? String) } ?? presets.first
                for raw in (chosen?["band_params"] as? [String]) ?? [] {
                    let p = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    guard p.count == 4, let fr = Float(p[1]), let q = Float(p[2]), let g = Float(p[3]) else { continue }
                    let kind: Band.Kind
                    switch p[0].lowercased() {
                    case "lowshelf": kind = .lowShelf
                    case "highshelf": kind = .highShelf
                    case "lowpass": kind = .lowPass
                    case "highpass": kind = .highPass
                    default: kind = .peaking
                    }
                    if kind == .peaking && abs(g) < 0.05 { continue }
                    bands.append(.init(kind: kind, frequency: fr, q: q, gain: g))
                }
            case "fir_filter":
                afterEQ = true
                fir = ((node["ir_freq"] as? [Any]) ?? []).map { f($0) }
            case "stereo_width":
                let ms = node["ms_crossfeed_params"] as? [String: Any] ?? [:]
                if (ms["enable"] as? Bool) ?? true {
                    let width = f(ms["width"] ?? node["width"]), mix = f(ms["mix_ratio"] ?? node["mix_ratio"])
                    if width > 0 { stereoWidth = 1 + (width - 1) * min(1, max(0, mix)) }
                }
            case "circle_360":
                rotate = Rotate(period: max(2, f(node["period"])), maxDelayMS: max(0.1, f(node["min_delay_time"])))
            case "env_acoustic":
                if let e = node["echo"] as? [String: Any], (e["enable"] as? Bool) ?? true {
                    echo = Echo(delays: ((e["delay_times"] as? [Any]) ?? []).map { f($0) },
                                gains: ((e["attenuation_ratio"] as? [Any]) ?? []).map { f($0) })
                }
                if let r = node["reverb"] as? [String: Any], (r["enable"] as? Bool) ?? true {
                    reverbRT60 = f(r["rt60"])
                    // 汽水 reverb_ratio 是混合权重，这里折成适中的湿声
                    reverbWet = max(f(r["dry2wet_ratio"]), min(0.35, f(node["reverb_ratio"]) * 0.05))
                }
            case "fdn_reverb":
                reverbWet = f(node["dry2wet_ratio"])
                reverbRT60 = f(node["rt60"])
            case "lite_reverb":
                reverbWet = f(node["drywet_ratio"])
                reverbRT60 = f(node["room_size"]) * 2
            case "drc":
                afterEQ = true
                drcEnabled = true
                drcThreshold = f(node["compressor_threshold"])
                drcRatio = max(1, f(node["compressor_ratio"]))
                drcAttackMS = f(node["attack_time"])
                drcReleaseMS = f(node["release_time"])
                postGain += f(node["make_up_gain"])
            default: break
            }
        }
        if !touched { return nil }
    }
}
