// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 局域网「浏览器登录」用的最小 HTTP/1.1 解析与应答（只依赖 Foundation）。
// 单独成文件，scripts/test-lan-login.sh 可以把它抽出来离线编译，核对请求解析与 JSON 形状。
import Foundation

/// 协议常量（手机服务与浏览器页 YDLanWebPage 共用，改动须两边同时改）。
public enum YDLanProtocol {
    public static let serviceType = "_yinduo-login._tcp"
    public static let version = "1"
    public static let defaultPort: UInt16 = 8899
    /// 服务最长开放时间：10 分钟后自动关闭。
    public static let lifetime: TimeInterval = 10 * 60
    /// 五家固定顺序与对外显示名。
    public static let platforms: [(id: String, name: String)] = [
        ("qishui", "汽水"), ("netease", "网易云"), ("qq", "QQ"), ("kugou", "酷狗"), ("bodian", "波点"),
    ]
    public static let qqChannels = ["qq", "wechat", "qqmusic"]
    /// 轮询状态的取值。
    public static let states = ["waiting", "scanned", "expired", "loggedIn", "error"]

    public static func instanceName(device: String) -> String { "音多-" + device }
    public static func txtRecord(build: String) -> [String: String] { ["v": version, "build": build] }
}

public struct YDLanRequest: Equatable {
    public let method: String
    /// 不含查询串的路径。
    public let path: String
    public let query: [String: String]
    public let headers: [String: String]   // 键为小写
    public let body: Data

    /// body 当 JSON 对象读；不是对象时返回空字典。
    public var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    public enum Parse: Equatable {
        case needMore
        case bad
        case done(YDLanRequest, consumed: Int)
    }

    /// 头部上限 16KB、正文上限 64KB：这个服务只收很小的 JSON。
    public static let maxHeader = 16 * 1024
    public static let maxBody = 64 * 1024

    public static func parse(_ buffer: Data) -> Parse {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeader ? .bad : .needMore
        }
        guard end.lowerBound <= maxHeader,
              let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return .bad }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .bad }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length: Int
        if let raw = headers["content-length"] {
            guard let n = Int(raw), n >= 0, n <= maxBody else { return .bad }
            length = n
        } else {
            if headers["transfer-encoding"] != nil { return .bad }   // 不支持分块，浏览器 fetch 小 JSON 固定带 Content-Length
            length = 0
        }
        let bodyStart = end.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return .needMore }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let target = String(start[1])
        let components = URLComponents(string: target.hasPrefix("/") ? target : "/" + target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let request = YDLanRequest(method: start[0].uppercased(), path: components?.path ?? target, query: query,
                                   headers: headers, body: Data(buffer[bodyStart..<bodyEnd]))
        return .done(request, consumed: buffer.distance(from: buffer.startIndex, to: bodyEnd))
    }

    public static func == (a: YDLanRequest, b: YDLanRequest) -> Bool {
        a.method == b.method && a.path == b.path && a.query == b.query && a.headers == b.headers && a.body == b.body
    }
}

public enum YDLanResponse {
    static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed",
                          409: "Conflict", 500: "Internal Server Error", 503: "Service Unavailable"]

    /// JSON 应答。`null` 用 NSNull 表示。不做跨域限制：一律带 Access-Control-Allow-*。
    public static func json(_ status: Int, _ object: Any) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return raw(status, body: body, contentType: "application/json; charset=utf-8")
    }

    public static func raw(_ status: Int, body: Data, contentType: String?) -> Data {
        var head = "HTTP/1.1 \(status) \(reasons[status] ?? "OK")\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Access-Control-Allow-Headers: Content-Type\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// CORS 预检。
    public static var preflight: Data { raw(204, body: Data(), contentType: nil) }

    // MARK: 各接口的 JSON 形状（协议里写死的字段，统一从这里出）

    public static func info(app: String = "音多", build: String, device: String,
                            platforms: [(id: String, name: String, loggedIn: Bool, nickname: String?)]) -> [String: Any] {
        ["app": app, "build": build, "device": device,
         "platforms": platforms.map { ["id": $0.id, "name": $0.name, "loggedIn": $0.loggedIn,
                                       "nickname": $0.nickname as Any? ?? NSNull()] as [String: Any] }]
    }

    /// payload 与 image 二选一，另一个为 null。
    public static func qr(token: String, payload: String?, image: Data?, expiresAt: Date) -> [String: Any] {
        ["token": token,
         "payload": payload as Any? ?? NSNull(),
         "image": image.map { $0.base64EncodedString() } as Any? ?? NSNull(),
         "expiresAt": Int(expiresAt.timeIntervalSince1970)]
    }

    public static func poll(state: String, nickname: String? = nil, message: String? = nil) -> [String: Any] {
        ["state": state, "nickname": nickname as Any? ?? NSNull(), "message": message as Any? ?? NSNull()]
    }

    public static func smsSent(retry: Int) -> [String: Any] { ["ok": true, "retry": retry] }

    public static func failure(_ message: String, code: Int? = nil) -> [String: Any] {
        ["ok": false, "message": message, "code": code as Any? ?? NSNull()]
    }
}
