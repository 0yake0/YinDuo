import Foundation
import simd

/// 一种鱼 = 一张俯视透明 PNG 精灵 + 游动参数。
/// 目录结构：`<root>/Fish/<id>/fish.json` + 精灵图。
/// 精灵要求：正上方俯视、身体水平、背景透明。
public struct FishSpecies: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var sprite: String = "sprite.png"
    /// 精灵里鱼头朝右为 true。
    public var headRight: Bool = true
    /// 体长，相对池子 √(宽×高)。
    public var length: Float = 0.17
    /// 巡游速度范围（相对 √面积 / 秒）。
    public var speed: SIMD2<Float> = [0.045, 0.11]
    /// 尾摆幅度（相对体长）。
    public var tailAmplitude: Float = 0.09
    /// 巡游时尾摆频率（Hz）。
    public var tailFrequency: Float = 1.4
    /// 0 贴水面 … 1 贴池底：影响影子距离与水色叠加。
    public var depth: Float = 0.6
    /// 会不会去啄落水的字。
    public var eatsWords: Bool = true

    public var baseURL: URL? = nil
    public var spriteURL: URL? { baseURL?.appendingPathComponent(sprite) }

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id, name, sprite, headRight, length, speed, tailAmplitude, tailFrequency, depth, eatsWords
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? d }
        sprite = try v(.sprite, sprite)
        headRight = try v(.headRight, headRight)
        length = try v(.length, length)
        speed = try v(.speed, speed)
        tailAmplitude = try v(.tailAmplitude, tailAmplitude)
        tailFrequency = try v(.tailFrequency, tailFrequency)
        depth = try v(.depth, depth)
        eatsWords = try v(.eatsWords, eatsWords)
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.baseURL == b.baseURL }
    public func hash(into h: inout Hasher) { h.combine(id) }
}
