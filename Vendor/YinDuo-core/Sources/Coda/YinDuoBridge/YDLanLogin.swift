// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 局域网「浏览器登录」服务：电脑浏览器打开 http://<手机IP>:<端口>/ 出各家二维码（页面见 YDLanWebPage）。
// Network.framework 的 NWListener 起一个最小 HTTP/1.1 服务并注册 Bonjour `_yinduo-login._tcp`。
// 出码 / 轮询 / 短信全部转调现成桥接：YDQishui（扫码 + 短信）、YDPlatforms（网易云 / 酷狗 / 波点）、
// YDQQLogin（QQ / 微信 / QQ 音乐 App 三种渠道）；登录成功后由它们照常走 MusicAccountManager.addAccount。
// 这里不另写登录逻辑，也绝不把凭证写进应答：接口只回二维码和状态（+ 昵称）。
// 协议常量与 JSON 形状在 YDLanHTTP.swift。
import Combine
import CoreImage
import Foundation
import ImageIO
import Network
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class YDLanLogin: ObservableObject {
    public static let shared = YDLanLogin()

    /// 连过这台手机的电脑。
    public struct Client: Identifiable, Equatable, Sendable {
        public let ip: String
        public var lastSeen: Date
        public var requests: Int
        public var id: String { ip }
    }

    /// 服务是否在跑（页面在前台、未到 10 分钟）。
    @Published public private(set) var isRunning = false
    /// 实际监听端口（默认 8899，被占用时系统随机分配）。
    @Published public private(set) var port: UInt16?
    /// 本机局域网 IPv4。
    @Published public private(set) var addresses: [String] = []
    @Published public private(set) var clients: [Client] = []
    /// Bonjour 实际注册上的实例名。
    @Published public private(set) var serviceName: String?
    /// 各平台最近一次出码后的状态：waiting / scanned（登录成功后清掉，改看账号表）。
    @Published public private(set) var scanStates: [String: String] = [:]
    /// 自动关闭的时刻。
    @Published public private(set) var stopsAt: Date?
    /// 最近一次关闭的原因 / 启动失败原因（给页面显示）。
    @Published public private(set) var notice: String?

    private var listener: NWListener?
    private var generation = 0
    private var wantsRunning = false
    private var autoStop: Task<Void, Never>?
    private var sessions: [String: Session] = [:]
    private var finished: [String: (token: String, nickname: String)] = [:]
    private var polling: Set<String> = []

    private init() {}

    // MARK: 开 / 关

    /// 页面出现时调用：开服务，10 分钟后自动关。
    public func start() {
        wantsRunning = true
        notice = nil
        stopsAt = Date().addingTimeInterval(YDLanProtocol.lifetime)
        autoStop?.cancel()
        autoStop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(YDLanProtocol.lifetime))
            guard !Task.isCancelled, let self, self.wantsRunning else { return }
            self.stop(notice: "已开放 10 分钟，服务自动关闭了")
        }
        openListener()
    }

    /// 页面关闭 / 10 分钟到：停服务，作废所有未完成的出码。
    public func stop(notice: String? = nil) {
        wantsRunning = false
        autoStop?.cancel(); autoStop = nil
        stopsAt = nil
        closeListener()
        for (_, session) in sessions { session.cancel() }
        sessions = [:]; finished = [:]; polling = []; scanStates = [:]
        clients = []
        self.notice = notice
    }

    /// App 进后台：只关监听（服务只在页面停在前台时运行），保留 10 分钟期限和出码会话。
    public func pause() {
        guard wantsRunning else { return }
        closeListener()
    }

    /// 回到前台：期限内重新开监听。
    public func resume() {
        guard wantsRunning, listener == nil else { return }
        if let stopsAt, stopsAt <= Date() { stop(notice: "已开放 10 分钟，服务自动关闭了"); return }
        openListener()
    }

    private func closeListener() {
        generation += 1
        listener?.cancel(); listener = nil
        isRunning = false
        port = nil
        serviceName = nil
    }

    /// 正在等系统起名（设备名拿不到时）：收到系统名后换成「音多-手机名」。
    private var probingName = false

    private func openListener(port wanted: NWEndpoint.Port? = NWEndpoint.Port(rawValue: YDLanProtocol.defaultPort)) {
        closeListener()
        generation += 1
        let gen = generation
        addresses = Self.localAddresses()
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let made: NWListener
        do {
            made = try wanted.map { try NWListener(using: params, on: $0) } ?? NWListener(using: params)
        } catch {
            if wanted != nil { openListener(port: nil); return }
            notice = "服务没开起来：\(error.localizedDescription)"
            return
        }
        // 设备名是通用型号（iOS 16+ 没有设备名权限）时先让系统起名（即手机名），收到后再换成「音多-手机名」。
        let device = Self.deviceName
        probingName = device == nil
        made.service = Self.service(device: device)
        made.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.listenerChanged(state, gen: gen, triedDefault: wanted != nil) }
        }
        made.serviceRegistrationUpdateHandler = { [weak self] change in
            Task { @MainActor in self?.registrationChanged(change, gen: gen) }
        }
        made.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection, gen: gen) }
        }
        listener = made
        made.start(queue: .main)
    }

    private static func service(device: String?) -> NWListener.Service {
        NWListener.Service(name: device.map(YDLanProtocol.instanceName(device:)), type: YDLanProtocol.serviceType, domain: nil,
                           txtRecord: NWTXTRecord(YDLanProtocol.txtRecord(build: build)))
    }

    private func listenerChanged(_ state: NWListener.State, gen: Int, triedDefault: Bool) {
        guard gen == generation, let listener else { return }
        switch state {
        case .ready:
            isRunning = true
            port = listener.port?.rawValue
        case .failed(let error):
            if triedDefault, case .posix(let code) = error, code == .EADDRINUSE {
                openListener(port: nil)   // 8899 被占：交给系统随机分配，以 Bonjour 公布的端口为准
                return
            }
            closeListener()
            notice = "服务出错：\(error.localizedDescription)"
        case .cancelled:
            isRunning = false
        default: break
        }
    }

    private func registrationChanged(_ change: NWListener.ServiceRegistrationChange, gen: Int) {
        guard gen == generation, case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint else { return }
        if probingName {
            // 系统起的名字就是手机名：记下来，换成「音多-手机名」重新公布（监听和端口不变）。
            probingName = false
            let device = name.hasPrefix("音多-") ? String(name.dropFirst(3)) : name
            UserDefaults.standard.set(device, forKey: Self.deviceNameKey)
            listener?.service = Self.service(device: device)
            return
        }
        serviceName = name
    }

    // MARK: 连接：读一个请求 → 回一个应答 → 关

    private func accept(_ connection: NWConnection, gen: Int) {
        guard gen == generation, wantsRunning else { connection.cancel(); return }
        let ip = Self.ip(of: connection.endpoint)
        connection.start(queue: .main)
        let received = Received()
        // 10 秒还没收完一个请求就断开（收完后出码可能要等平台十几秒，不受此限）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak connection] in
            if let connection, !received.done, connection.state != .cancelled { connection.cancel() }
        }
        receive(connection, buffer: Data(), ip: ip, received: received)
    }

    private final class Received: @unchecked Sendable { var done = false }

    private func receive(_ connection: NWConnection, buffer: Data, ip: String, received: Received) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                var buffer = buffer
                if let data { buffer.append(data) }
                switch YDLanRequest.parse(buffer) {
                case .done(let request, _):
                    received.done = true
                    self.touch(ip)
                    let response = await self.respond(request)
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                case .bad:
                    connection.send(content: YDLanResponse.json(400, YDLanResponse.failure("请求格式不对")),
                                    completion: .contentProcessed { _ in connection.cancel() })
                case .needMore:
                    if error != nil || isComplete { connection.cancel(); return }
                    self.receive(connection, buffer: buffer, ip: ip, received: received)
                }
            }
        }
    }

    private func touch(_ ip: String) {
        if let i = clients.firstIndex(where: { $0.ip == ip }) {
            clients[i].lastSeen = Date(); clients[i].requests += 1
        } else {
            clients.append(Client(ip: ip, lastSeen: Date(), requests: 1))
        }
    }

    // MARK: 路由

    func respond(_ request: YDLanRequest) async -> Data {
        if request.method == "OPTIONS" { return YDLanResponse.preflight }
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"), ("GET", "/login"):
            return YDLanResponse.raw(200, body: Data(YDLanWebPage.html.utf8), contentType: "text/html; charset=utf-8")
        case ("GET", "/favicon.ico"):
            return YDLanResponse.raw(204, body: Data(), contentType: nil)
        case ("GET", "/api/qr.png"):
            guard let png = Self.qrPNG(request.query["text"] ?? "") else {
                return YDLanResponse.json(400, YDLanResponse.failure("text 不能为空"))
            }
            return YDLanResponse.raw(200, body: png, contentType: "image/png")
        case ("GET", "/api/info"):
            return YDLanResponse.json(200, info())
        case ("POST", "/api/qr"):
            return await createQR(request.json)
        case ("GET", "/api/qr/poll"):
            return YDLanResponse.json(200, await poll(platform: request.query["platform"] ?? "", token: request.query["token"] ?? ""))
        case ("POST", "/api/qishui/sms/send"):
            return await smsSend(request.json)
        case ("POST", "/api/qishui/sms/login"):
            return YDLanResponse.json(200, await smsLogin(request.json))
        case (_, "/api/info"), (_, "/api/qr"), (_, "/api/qr/poll"), (_, "/api/qishui/sms/send"), (_, "/api/qishui/sms/login"):
            return YDLanResponse.json(405, YDLanResponse.failure("请求方法不对"))
        default:
            return YDLanResponse.json(404, YDLanResponse.failure("没有这个接口"))
        }
    }

    func info() -> [String: Any] {
        let core = YDAggCore.shared
        return YDLanResponse.info(build: Self.build, device: Self.deviceName ?? Self.genericName,
                                  platforms: YDLanProtocol.platforms.map { p in
                                      (p.id, p.name, core.isLoggedIn(p.id), core.nickname(p.id))
                                  })
    }

    // MARK: 出码

    private func createQR(_ body: [String: Any]) async -> Data {
        let platform = body["platform"] as? String ?? ""
        guard YDLanProtocol.platforms.contains(where: { $0.id == platform }) else {
            return YDLanResponse.json(400, YDLanResponse.failure("platform 只能是 qishui / netease / qq / kugou / bodian"))
        }
        let channel = (body["channel"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "qq"
        if platform == "qq", !YDLanProtocol.qqChannels.contains(channel) {
            return YDLanResponse.json(400, YDLanResponse.failure("channel 只能是 qq / wechat / qqmusic"))
        }
        sessions[platform]?.cancel()
        sessions[platform] = nil
        finished[platform] = nil
        polling.remove(platform)
        do {
            let session: Session
            switch platform {
            case "qishui":
                let qr = try await YDQishui.shared.startQRLogin()
                session = .qishui(token: qr.token, payload: qr.payload, expiresAt: qr.expiresAt)
            case "qq":
                session = .qq(try await QQScan.begin(YDQQChannel(rawValue: channel) ?? .qq) { [weak self] state in
                    self?.qqChanged(state)
                })
            default:
                let qr = try await YDPlatforms.shared.startQRLogin(platform)
                session = .platform(qr, expiresAt: Date().addingTimeInterval(Self.qrLifetime[platform] ?? 180))
            }
            guard wantsRunning else { session.cancel(); return YDLanResponse.json(503, YDLanResponse.failure("服务已关闭")) }
            sessions[platform] = session
            scanStates[platform] = "waiting"
            return YDLanResponse.json(200, YDLanResponse.qr(token: session.token, payload: session.payload,
                                                            image: session.image.map(Self.png), expiresAt: session.expiresAt))
        } catch {
            let (message, code) = Self.describe(error)
            return YDLanResponse.json(500, YDLanResponse.failure(message, code: code))
        }
    }

    /// 各平台码的大致有效期（秒）；以轮询返回的 expired 为准，这里只给电脑端倒计时用。
    static let qrLifetime: [String: TimeInterval] = ["netease": 300, "kugou": 300, "bodian": 300]

    // MARK: 轮询（电脑端驱动：每问一次，就转调一次对应平台的 poll）

    private func poll(platform: String, token: String) async -> [String: Any] {
        if let done = finished[platform], done.token == token {
            return YDLanResponse.poll(state: "loggedIn", nickname: done.nickname)
        }
        guard let session = sessions[platform] else {
            return YDLanResponse.poll(state: "expired", message: "没有这张二维码，请重新出码")
        }
        guard session.token == token else {
            return YDLanResponse.poll(state: "expired", message: "二维码已更换，请用新的")
        }
        if case .qq(let scan) = session { return finish(platform, token: token, scan.snapshot) }
        // 同一平台上一次还没回来就先回上次的状态，不叠请求。
        guard !polling.contains(platform) else { return YDLanResponse.poll(state: scanStates[platform] ?? "waiting") }
        polling.insert(platform); defer { polling.remove(platform) }
        let result: (state: String, nickname: String?, message: String?)
        do {
            let state: YDQRState
            switch session {
            case .qishui(let token, _, _): state = try await YDQishui.shared.pollQRLogin(token: token)
            case .platform(let qr, _): state = try await YDPlatforms.shared.pollQRLogin(qr)
            case .qq: return YDLanResponse.poll(state: "error")
            }
            switch state {
            case .waiting: result = ("waiting", nil, nil)
            case .scanned: result = ("scanned", nil, nil)
            // 汽水的 processing = 还没到下一次可问的时刻 / 平台让稍候：沿用上一次的状态。
            case .processing: result = (scanStates[platform] ?? "waiting", nil, nil)
            case .expired: result = ("expired", nil, "二维码过期了，请重新出码")
            case .loggedIn(let name): result = ("loggedIn", name, nil)
            }
        } catch {
            result = ("error", nil, Self.describe(error).message)
        }
        guard sessions[platform]?.token == token else { return YDLanResponse.poll(state: "expired", message: "二维码已更换，请用新的") }
        return finish(platform, token: token, result)
    }

    private func finish(_ platform: String, token: String, _ r: (state: String, nickname: String?, message: String?)) -> [String: Any] {
        switch r.state {
        case "loggedIn":
            finished[platform] = (token, r.nickname ?? "")
            sessions[platform] = nil
            scanStates[platform] = nil
        case "expired", "error":
            sessions[platform]?.cancel()
            sessions[platform] = nil
            scanStates[platform] = nil
        default:
            scanStates[platform] = r.state
        }
        return YDLanResponse.poll(state: r.state, nickname: r.nickname, message: r.message)
    }

    /// QQ 渠道是 YDQQLogin 自己在跑的长任务：状态一变就同步到页面。
    private func qqChanged(_ state: String) {
        guard sessions["qq"] != nil else { return }
        switch state {
        case "waiting", "scanned": scanStates["qq"] = state
        default: scanStates["qq"] = nil
        }
    }

    // MARK: 汽水短信

    private func smsSend(_ body: [String: Any]) async -> Data {
        let phone = Self.text(body["phone"])
        do {
            let retry = try await YDQishui.shared.sendSmsCode(phone: phone)
            return YDLanResponse.json(200, YDLanResponse.smsSent(retry: retry))
        } catch {
            let (message, code) = Self.describe(error)
            return YDLanResponse.json(200, YDLanResponse.failure(message, code: code))
        }
    }

    private func smsLogin(_ body: [String: Any]) async -> [String: Any] {
        do {
            let name = try await YDQishui.shared.smsLogin(phone: Self.text(body["phone"]), code: Self.text(body["code"]))
            return YDLanResponse.poll(state: "loggedIn", nickname: name)
        } catch {
            return YDLanResponse.poll(state: "error", message: Self.describe(error).message)
        }
    }

    // MARK: 小工具

    static func text(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    /// 错误 → 中文提示 + 平台错误码（有的话）。
    static func describe(_ error: Error) -> (message: String, code: Int?) {
        if case QishuiError.loginRejected(let code, _) = error { return (error.localizedDescription, code) }
        if case QishuiError.business(let code) = error { return (error.localizedDescription, code) }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return (message, YDLoginForms.trailingCode(message))
    }

    /// 浏览器页用：把扫码内容（链接）画成二维码 PNG（白底黑码，每模块 8px）。
    static func qrPNG(_ text: String) -> Data? {
        guard !text.isEmpty, let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg).pngData()
    }

    /// 协议要求 image 是 PNG：已是 PNG 原样返回，否则（如微信给的 JPEG）用 ImageIO 转一次。
    static func png(_ data: Data) -> Data {
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return data }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : data
    }

    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    static let deviceNameKey = "ydLanDeviceName"
    static var genericName: String {
        #if canImport(UIKit)
        return UIDevice.current.model
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }
    /// 手机名。iOS 16+ 没有设备名权限时 UIDevice.name 只给「iPhone」：这时用 Bonjour 系统起名记下的名字，
    /// 还没有就返回 nil（openListener 会先让系统起名再重注册）。
    static var deviceName: String? {
        #if canImport(UIKit)
        let name = UIDevice.current.name
        if !name.isEmpty, name != UIDevice.current.model { return name }
        #endif
        return UserDefaults.standard.string(forKey: deviceNameKey)
    }

    static func ip(of endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "\(endpoint)" }
        var text: String
        switch host {
        case .ipv4(let a): text = "\(a)"
        case .ipv6(let a): text = "\(a)"
        case .name(let n, _): text = n
        @unknown default: text = "\(host)"
        }
        if let pct = text.firstIndex(of: "%") { text = String(text[..<pct]) }
        if text.hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
        return text
    }

    /// 本机局域网 IPv4（Wi-Fi en0 优先，其次个人热点 bridge）。
    public static func localAddresses() -> [String] {
        var found: [(name: String, ip: String)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let item = cursor?.pointee {
            defer { cursor = item.ifa_next }
            let flags = Int32(item.ifa_flags)
            guard let addr = item.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }
            found.append((name, ip))
        }
        return found.sorted { ($0.name == "en0" ? 0 : 1, $0.name) < ($1.name == "en0" ? 0 : 1, $1.name) }.map(\.ip)
    }
}

// MARK: 出码会话

@MainActor
private enum Session {
    case qishui(token: String, payload: String, expiresAt: Date)
    case platform(YDPlatformQR, expiresAt: Date)
    case qq(QQScan)

    var token: String {
        switch self {
        case .qishui(let token, _, _): return token
        case .platform(let qr, _): return qr.token
        case .qq(let scan): return scan.token
        }
    }
    var payload: String? {
        switch self {
        case .qishui(_, let payload, _): return payload
        case .platform(let qr, _): return qr.image == nil ? qr.payload : nil
        case .qq: return nil
        }
    }
    var image: Data? {
        switch self {
        case .qishui: return nil
        case .platform(let qr, _): return qr.image
        case .qq(let scan): return scan.image
        }
    }
    var expiresAt: Date {
        switch self {
        case .qishui(_, _, let at), .platform(_, let at): return at
        case .qq(let scan): return scan.expiresAt
        }
    }

    func cancel() {
        switch self {
        case .qishui: YDQishui.shared.cancelLogin()
        // YDPlatforms 只为网易云留了登录会话（cancelLogin 会连 QQ 旧会话一起清，这里 QQ 不走它）；酷狗 / 波点无状态。
        case .platform(let qr, _): if qr.provider == "netease" { YDPlatforms.shared.cancelLogin() }
        case .qq(let scan): scan.cancel()
        }
    }
}

/// QQ 三种渠道：YDQQLogin.scanLogin 是「出码 → 等扫码 → 存账号」一整个长任务，
/// 这里在后台跑它，把第一张码交给 /api/qr，把状态交给 /api/qr/poll。
@MainActor
private final class QQScan {
    let token = UUID().uuidString
    let expiresAt: Date
    private(set) var image: Data?
    private var state = "waiting"
    private var nickname: String?
    private var message: String?
    private var task: Task<Void, Never>?

    private init(_ channel: YDQQChannel) {
        expiresAt = Date().addingTimeInterval(channel == .qq ? 120 : 180)
    }

    var snapshot: (state: String, nickname: String?, message: String?) { (state, nickname, message) }

    static func begin(_ channel: YDQQChannel, onState: @escaping @MainActor (String) -> Void) async throws -> QQScan {
        let scan = QQScan(channel)
        scan.task = Task { @MainActor [scan] in
            do {
                let name = try await YDQQLogin.shared.scanLogin(channel, fresh: true, onImage: { data in
                    if scan.image == nil { scan.image = data }
                }, onStatus: { text in
                    // YDQQLogin 的状态文案：「已扫码，请在…里点确认」/「等待使用…扫码」。
                    scan.state = text.contains("已扫码") ? "scanned" : "waiting"
                    onState(scan.state)
                })
                scan.state = "loggedIn"; scan.nickname = name
            } catch is CancellationError {
                scan.state = "expired"; scan.message = "已取消"
            } catch {
                let text = YDLanLogin.describe(error).message
                scan.state = text.contains("过期") ? "expired" : "error"
                scan.message = text
            }
            onState(scan.state)
        }
        // 等第一张码（最多 25 秒）；任务先失败就把错误抛给 /api/qr。
        let deadline = Date().addingTimeInterval(25)
        while scan.image == nil {
            if scan.state == "error" || scan.state == "expired" {
                throw YDPlatformError.unavailable(scan.message ?? "QQ 出码失败")
            }
            if Date() > deadline { scan.cancel(); throw YDPlatformError.unavailable("QQ 出码超时，请重试") }
            try await Task.sleep(for: .milliseconds(100))
        }
        return scan
    }

    func cancel() {
        task?.cancel(); task = nil
        YDQQLogin.shared.cancel()
    }
}
