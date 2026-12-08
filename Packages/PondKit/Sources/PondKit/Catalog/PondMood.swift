import simd

// 听歌模式染色：进某个模式时把水色 / 焦散 / 池壁轻轻染成该模式主色，退出恢复。
// 只调色调，不换主题、不动贴图。纯逻辑，不依赖 UIKit（scripts/test-listening-mode.sh 直接编译它）。
// MARK: - 染色核心

/// 染色的缓动状态：强度和颜色都逐帧缓过去，模式之间切换不跳色。
public struct PondMoodFade: Equatable {
    /// 目标颜色（0…1 RGB）。nil = 不染。
    public private(set) var color: SIMD3<Float>?
    /// 染色强度上限（0…1）。0.4 =「轻微」。
    public var strength: Float = 0.4
    /// 当前实际染色程度（缓动中）。
    public private(set) var level: Float = 0
    /// 当前实际颜色（缓动中）。
    public private(set) var shown: SIMD3<Float> = [1, 1, 1]

    public init() {}

    public var target: Float { color == nil ? 0 : strength }

    public mutating func set(_ c: SIMD3<Float>?) {
        if let c {
            if level == 0 { shown = c }   // 从不染开始：直接定色，只缓强度
            color = c
        } else {
            color = nil
        }
    }

    /// 走一帧；返回这一帧有没有变化（变了才需要重算主题参数）。
    public mutating func step(dt: Double) -> Bool {
        let k = Float(min(1, max(0, dt) * 2.0))
        let goal = color ?? shown
        let colorMoving = simd_length(goal - shown) > 0.002
        guard level != target || colorMoving else { return false }
        level += (target - level) * k
        if abs(level - target) < 0.003 { level = target }
        shown += (goal - shown) * k
        if simd_length(goal - shown) <= 0.002 { shown = goal }
        return true
    }
}

extension PondTheme {
    /// 情绪染色：水的吸收色、光色（焦散 / 高光跟着光色走）、池壁深色、倒影天空向主色靠，k = 0 原样。
    /// 吸收色保持原来的明度，只换色相；目标色先去掉两成饱和度，k = 1 也只是「偏这个色」，不会整池变成纯色。
    public func moodTinted(_ color: SIMD3<Float>, _ k: Float) -> PondTheme {
        let k = max(0, min(1, k))
        guard k > 0 else { return self }
        func lum(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3<Float>(0.299, 0.587, 0.114)) }
        func toward(_ a: SIMD3<Float>, _ amt: Float) -> SIMD3<Float> {
            let l = lum(a)
            let grey = SIMD3<Float>(repeating: 1)
            // 主色去掉两成饱和度，再缩放回原明度：只换色相，亮度不动。
            var target = grey + (color / max(simd_reduce_max(color), 0.05) - grey) * 0.8
            target *= l / max(lum(target), 0.01)
            target = simd_clamp(target, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1.3))
            return a + (target - a) * amt
        }
        var n = self
        n.waterTint = toward(waterTint, k)
        n.lightColor = toward(lightColor, k * 0.7)
        n.deepColor = deepColor + (color * 0.12 - deepColor) * (k * 0.8)
        n.skyTop = toward(skyTop, k * 0.5)
        n.skyBottom = toward(skyBottom, k * 0.5)
        return n
    }
}
// MARK: - 染色核心结束
