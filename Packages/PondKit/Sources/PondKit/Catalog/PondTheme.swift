import Foundation
import simd

/// 一个池底主题 = 一张池底照片 + 一组水体/光照参数。
/// 目录结构：`<root>/Themes/<id>/theme.json` + 池底图片。
/// 所有参数都有默认值，manifest 只需写想改的字段。
public struct PondTheme: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// 池底图片文件名（相对主题目录）。
    public var bed: String = "bed.jpg"
    /// >1 放大池底（石头更大）。
    public var bedScale: Float = 1
    /// 池底图对齐："center"（默认居中裁切）/ "top"（贴顶：长图里池沿正下方那一行贴住池子上沿，和上半屏连成一张图）
    public var bedAlign: String = "center"
    /// 水面倒映的天空/树影（仰拍照片，文件不存在就用 skyTop/skyBottom 渐变）。
    public var sky: String = "sky.jpg"
    /// 倒影强度（乘在菲涅尔上）。
    public var reflection: Float = 2.2
    /// 掉进池子的字里有多少比例是"鱼食"（会被鱼吃掉）。
    public var feedRatio: Float = 0.45

    /// 水对颜色的吸收（乘法），决定水的颜色倾向。
    public var waterTint: SIMD3<Float> = [0.86, 0.95, 0.93]
    /// 池壁/深处颜色，边缘向它过渡。
    public var deepColor: SIMD3<Float> = [0.03, 0.12, 0.14]
    /// 反射天空：上方（靠折痕/远处）与下方颜色。
    public var skyTop: SIMD3<Float> = [0.62, 0.72, 0.78]
    public var skyBottom: SIMD3<Float> = [0.10, 0.16, 0.20]
    public var lightColor: SIMD3<Float> = [1.0, 0.97, 0.90]
    /// 光源方向（屏幕坐标：x 右、y 下、z 朝向观察者）。
    public var lightDirection: SIMD3<Float> = [0.3, -0.75, 0.6]

    /// 折射位移（点）。越大水越"深"。
    public var refraction: Float = 14
    /// 焦散强度 0…1+。
    public var caustics: Float = 0.55
    /// 焦散网格尺寸（点）。
    public var causticScale: Float = 80
    public var specular: Float = 1.2
    public var edgeShadow: Float = 0.55
    public var brightness: Float = 1
    /// 每步波速衰减（0.98–0.997）。
    public var damping: Float = 0.995
    /// 每秒模拟步数，越大波传得越快。
    public var waveSpeed: Float = 110
    /// 环境细涟漪：每秒随机点的个数。
    public var ambientRipples: Float = 1.2
    /// 微风在水面上的起伏强度。
    public var breeze: Float = 0.4
    /// 鱼离池底的高度系数（影响影子偏移）。
    public var fishDepth: Float = 1
    /// 主题推荐的鱼。
    public var defaultFish: [String] = []

    /// 夜间调色 0…1（睡眠模式运行时设置，不写入 JSON）：倒影天空图跟着压暗变暖，最终画面再去掉大部分蓝光。
    public var night: Float = 0

    /// 加载时填入的主题目录，不写入 JSON。
    public var baseURL: URL? = nil

    public var bedURL: URL? { baseURL?.appendingPathComponent(bed) }
    public var skyURL: URL? { baseURL?.appendingPathComponent(sky) }

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id, name, bed, bedScale, bedAlign, sky, reflection, feedRatio, waterTint, deepColor, skyTop, skyBottom, lightColor, lightDirection
        case refraction, caustics, causticScale, specular, edgeShadow, brightness, damping, waveSpeed
        case ambientRipples, breeze, fishDepth, defaultFish
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? d }
        bed = try v(.bed, bed)
        bedScale = try v(.bedScale, bedScale)
        bedAlign = try v(.bedAlign, bedAlign)
        sky = try v(.sky, sky)
        reflection = try v(.reflection, reflection)
        feedRatio = try v(.feedRatio, feedRatio)
        waterTint = try v(.waterTint, waterTint)
        deepColor = try v(.deepColor, deepColor)
        skyTop = try v(.skyTop, skyTop)
        skyBottom = try v(.skyBottom, skyBottom)
        lightColor = try v(.lightColor, lightColor)
        lightDirection = try v(.lightDirection, lightDirection)
        refraction = try v(.refraction, refraction)
        caustics = try v(.caustics, caustics)
        causticScale = try v(.causticScale, causticScale)
        specular = try v(.specular, specular)
        edgeShadow = try v(.edgeShadow, edgeShadow)
        brightness = try v(.brightness, brightness)
        damping = try v(.damping, damping)
        waveSpeed = try v(.waveSpeed, waveSpeed)
        ambientRipples = try v(.ambientRipples, ambientRipples)
        breeze = try v(.breeze, breeze)
        fishDepth = try v(.fishDepth, fishDepth)
        defaultFish = try v(.defaultFish, defaultFish)
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.baseURL == b.baseURL }
    public func hash(into h: inout Hasher) { h.combine(id) }
}
