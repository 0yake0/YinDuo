import CoreGraphics
import Foundation
import ImageIO
import simd

/// 封面读图：ImageIO 直接出缩略图（不解整张大图），再居中裁成正方形（= scaledToFill）。
enum PondCoverImage {
    final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }

    static func load(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // 居中裁成正方形，并统一重绘成 RGBA8（ImageIO 缩略图在 iOS 上常是 BGRA/小端，
        // 直接交给 MTKTextureLoader 会红蓝互换——模拟器实测橙色封面变成青蓝）
        let side = min(img.width, img.height)
        let crop = CGRect(x: (img.width - side) / 2, y: (img.height - side) / 2, width: side, height: side)
        let sq = img.width == img.height ? img : (img.cropping(to: crop) ?? img)
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return sq }
        ctx.interpolationQuality = .high
        ctx.draw(sq, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage() ?? sq
    }
}

/// 水底封面：一张专辑封面像方瓷砖一样沉到池底、躺在那儿，被水折射、焦散流过，鱼从上面游过。
/// 旁边可以再沉一行歌名歌手（App 侧画好的立体字图），跟封面一起沉、一起浮、一起换。
///
/// 只有一个进度 `p`：0 = 不在（还在水面上方 / 已浮走），1 = 落定在池底。
/// 沉下去 = p 0→1（约 0.8 秒），浮上来 = p 1→0（约 0.55 秒）走同一条曲线反过来：
/// 越接近水面越大、越糊、越亮、影子离得越远。换封面 / 换歌名时先把旧的浮走，再沉新的。
/// 落点变了（歌词盖板拉开把它往下推、转屏）不重新沉，而是贴着池底滑过去（约 0.25 秒跟上）。
public final class PondCoverAnimator {
    /// 落点（池子视图坐标，点）与圆角
    public var rect: CGRect = .zero
    public var cornerRadius: CGFloat = 14
    /// 想不想让封面在水底
    public var wantShown = false
    /// 歌名要不要显示（歌词盖板拉开、盖板上已经有歌名时淡掉，免得两份）
    public var captionShown = true

    public static let sinkTime: Float = 0.8
    public static let riseTime: Float = 0.55
    public static let swapTime: Float = 0.32
    static let captionFadeTime: Float = 0.3

    public private(set) var progress: Float = 0
    private(set) var image: CGImage?
    private(set) var key = ""
    /// 沉在封面旁边的歌名歌手（预乘 alpha）
    private(set) var caption: CGImage?
    private(set) var captionKey = ""
    /// 歌名落点（池子视图坐标，点；和 rect 同一时刻的目标位置）
    public private(set) var captionRect: CGRect = .zero
    private var captionFade: Float = 1
    /// 这一帧实际画在哪（缓动追 rect）
    private(set) var shownRect: CGRect = .zero

    private struct Content {
        var image: CGImage?; var key: String
        var caption: CGImage?; var captionKey: String; var captionRect: CGRect
    }
    private var pending: Content?
    private var landed = false

    public init() {}

    /// 换封面：同一张（key 相同）不动；已经在水底就先浮走旧的再沉新的。歌名保持不变。
    public func setImage(_ img: CGImage?, key: String) {
        setContent(img, key: key, caption: caption, captionKey: captionKey, captionRect: captionRect)
    }

    /// 换封面 + 歌名：两样都没变只更新歌名落点；有一样变了（换歌）就先浮走旧的再沉新的。
    public func setContent(_ img: CGImage?, key: String, caption: CGImage?, captionKey: String, captionRect: CGRect) {
        if key == self.key && captionKey == self.captionKey && !key.isEmpty {
            // 要的就是正在显示的这份：排着的换装（过时请求挂上的）作废，只更新歌名落点
            pending = nil
            self.captionRect = captionRect
            return
        }
        if let p = pending, p.key == key, p.captionKey == captionKey {
            pending?.captionRect = captionRect
            return
        }
        let c = Content(image: img, key: key, caption: caption, captionKey: captionKey, captionRect: captionRect)
        if progress <= 0.001 { apply(c); pending = nil } else { pending = c }
    }

    private func apply(_ c: Content) {
        image = c.image; key = c.key
        caption = c.caption; captionKey = c.captionKey; captionRect = c.captionRect
    }

    /// 正在显示（或排队要换上）的就是这张封面 + 这行歌名
    func isShowing(key: String, captionKey: String) -> Bool {
        if let p = pending { return p.key == key && p.captionKey == captionKey }
        return self.key == key && self.captionKey == captionKey
    }

    /// 内容没变、只是排版变了：只挪歌名落点
    func moveCaption(_ r: CGRect) {
        if pending != nil { pending?.captionRect = r } else { captionRect = r }
    }

    var currentKey: String { key }
    var hasPendingSwap: Bool { pending != nil }

    // MARK: 请求编号（异步读图只认最后一次）
    //
    // 进后台时系统按切换器快照的尺寸把界面重排一遍（宽度、封面边长都会变），字图 key 带宽度
    // → 每次都走异步读图。这些过时请求的回调晚于最新一次回来，会把过时的字图 + 落点挂成 pending
    // 换装，回前台第一帧换上 → 歌名相对封面错位。所以每次 setCover 先领一个号，回调只认最新的号。

    private(set) var requestSeq = 0
    /// 每次 setCover 调一次：领号（之前发出去、还没回来的读图全部作废）
    func nextRequest() -> Int {
        requestSeq &+= 1
        return requestSeq
    }
    /// 异步读图回来交货：不是最新的号就丢掉。返回 true = 用上了
    @discardableResult
    func deliver(_ req: Int, image img: CGImage?, key: String, caption: CGImage?, captionKey: String,
                 captionRect: CGRect) -> Bool {
        guard req == requestSeq else { return false }
        setContent(img, key: key, caption: caption, captionKey: captionKey, captionRect: captionRect)
        return true
    }
    /// 旧接口（只换封面）同样按号交货
    @discardableResult
    func deliverImage(_ req: Int, image img: CGImage?, key: String) -> Bool {
        guard req == requestSeq else { return false }
        setImage(img, key: key)
        return true
    }

    private var gliding: Bool {
        progress > 0.001 && (abs(shownRect.minX - rect.minX) > 0.25 || abs(shownRect.minY - rect.minY) > 0.25
                             || abs(shownRect.width - rect.width) > 0.25)
    }
    private var captionTarget: Float { captionShown ? 1 : 0 }

    /// 动画中（渲染器据此保持满帧）
    public var animating: Bool {
        pending != nil || (wantShown && image != nil && progress < 1) || (!wantShown && progress > 0)
            || gliding || (progress > 0 && captionFade != captionTarget)
    }

    /// 封面完全落定（可以点它）
    public var settled: Bool { wantShown && progress >= 1 && pending == nil && image != nil }

    /// 推进一帧；返回 true = 这一帧刚落到池底（渲染器在落点激起一圈涟漪）
    @discardableResult
    func step(dt: Float) -> Bool {
        var hit = false
        if pending != nil {
            progress = max(0, progress - dt / Self.swapTime)
            if progress <= 0, let p = pending {
                apply(p)
                pending = nil
                landed = false
            }
        } else if wantShown && image != nil {
            progress = min(1, progress + dt / Self.sinkTime)
            if progress >= 1 && !landed {
                landed = true
                hit = true
            }
        } else {
            progress = max(0, progress - dt / Self.riseTime)
        }
        if progress < 0.6 { landed = false }
        // 落点：还没入水 = 直接到位；在水里 = 贴着池底滑过去
        if progress <= 0.001 || shownRect.width < 1 {
            shownRect = rect
        } else {
            let k = CGFloat(1 - exp(-dt * 11))
            shownRect = CGRect(x: shownRect.minX + (rect.minX - shownRect.minX) * k,
                               y: shownRect.minY + (rect.minY - shownRect.minY) * k,
                               width: shownRect.width + (rect.width - shownRect.width) * k,
                               height: shownRect.height + (rect.height - shownRect.height) * k)
            if !gliding { shownRect = rect }
        }
        let ct = captionTarget
        if progress <= 0.001 {
            captionFade = ct
        } else if captionFade < ct {
            captionFade = min(ct, captionFade + dt / Self.captionFadeTime)
        } else if captionFade > ct {
            captionFade = max(ct, captionFade - dt / Self.captionFadeTime)
        }
        return hit
    }

    /// 这一帧给着色器的参数。lightDir = 主题光方向（影子朝反方向偏）。
    func frame(lightDir: SIMD3<Float>) -> PondCoverFrame? {
        let r = shownRect.width > 4 ? shownRect : rect
        guard progress > 0.001, image != nil, r.width > 4 else { return nil }
        let s = progress
        // 离池底多高：先快后慢（越沉越慢，落定前那一下很轻）
        let lift = (1 - s) * (1 - s)
        let scale = 1 + 0.24 * lift
        let alpha = min(1, s / 0.32)
        let a = alpha * alpha * (3 - 2 * alpha)
        let L = simd_normalize(lightDir)
        let dir = SIMD2<Float>(-L.x, -L.y)
        let shadow = dir * (2.5 + 36 * lift) + SIMD2<Float>(0, 2.5 + 8 * lift)
        let half = SIMD2<Float>(Float(r.width), Float(r.height)) * 0.5 * scale
        // 刚入水时略偏上（从水面那一侧沉下来）
        let c = SIMD2<Float>(Float(r.midX), Float(r.midY) - 14 * lift)
        // 歌名：相对封面的位置按目标排版算，跟着封面一起滑、一起按封面中心放大
        var cap: SIMD4<Float> = .zero
        var capAlpha: Float = 0
        if caption != nil, captionRect.width > 4, captionFade > 0.001 {
            let rel = SIMD2<Float>(Float(captionRect.midX - rect.midX), Float(captionRect.midY - rect.midY))
                * Float(r.width / max(rect.width, 1))
            let cc = c + rel * scale
            cap = [cc.x, cc.y, Float(captionRect.width) * 0.5 * scale, Float(captionRect.height) * 0.5 * scale]
            let f = captionFade * captionFade * (3 - 2 * captionFade)
            capAlpha = a * f
        }
        return PondCoverFrame(image: image, key: key,
                              rect: [c.x, c.y, half.x, half.y],
                              alpha: a, radius: Float(cornerRadius) * scale,
                              blur: 4.2 * lift, lift: lift, shadow: shadow, bright: 0.16 * lift,
                              caption: capAlpha > 0 ? caption : nil, captionKey: captionKey,
                              captionRect: cap, captionAlpha: capAlpha)
    }
}

/// 水面倒影：半折叠时上半屏是封面类样式（完整封面 / 铺满 / 封面流），封面在下半屏水面靠折痕处投一个轻微倒影。
///
/// 折痕当镜面：上半屏离折痕 d 的那一行，倒影就在池子顶边往下 d × squash 处（掠射看水面，倒影压扁一点）。
/// 只管「倒影透明度」一个数：换封面先淡出旧的再淡入新的；和水底封面共用同一张 CGImage / 同一张贴图（按路径认）。
public final class PondReflection {
    /// 镜像几何（池子坐标，点）
    public struct Spec: Equatable {
        /// 封面中心的 x
        public var centerX: CGFloat
        /// 封面中心在折痕上方多远
        public var aboveFold: CGFloat
        /// 封面边长（正方形）
        public var side: CGFloat
        /// 倒影纵向压扁（1 = 不压）
        public var squash: CGFloat
        /// 最浓处的不透明度（0.15–0.25）
        public var strength: CGFloat
        /// 从池子顶边往下多远淡没
        public var fade: CGFloat
        public init(centerX: CGFloat, aboveFold: CGFloat, side: CGFloat, squash: CGFloat = 0.72,
                    strength: CGFloat = 0.22, fade: CGFloat = 170) {
            self.centerX = centerX; self.aboveFold = aboveFold; self.side = side
            self.squash = squash; self.strength = strength; self.fade = fade
        }
    }

    public var spec = Spec(centerX: 0, aboveFold: 0, side: 0)
    public var wantShown = false
    public static let fadeTime: Float = 0.45

    public private(set) var alpha: Float = 0
    private(set) var image: CGImage?
    private(set) var key = ""
    private var pending: (CGImage?, String)?

    public init() {}

    public func setImage(_ img: CGImage?, key: String) {
        if key == self.key && pending == nil { return }
        if key == pending?.1 { return }
        if alpha <= 0.001 { image = img; self.key = key; pending = nil } else { pending = (img, key) }
    }

    var currentKey: String { key }
    var hasPendingSwap: Bool { pending != nil }

    public var animating: Bool {
        pending != nil || (wantShown && image != nil && alpha < 1) || (!wantShown && alpha > 0)
    }

    func step(dt: Float) {
        if pending != nil {
            alpha = max(0, alpha - dt / (Self.fadeTime * 0.6))
            if alpha <= 0, let (img, k) = pending { image = img; key = k; pending = nil }
        } else if wantShown && image != nil {
            alpha = min(1, alpha + dt / Self.fadeTime)
        } else {
            alpha = max(0, alpha - dt / Self.fadeTime)
        }
    }

    /// 给着色器：refl = (中心x, 折痕上方距离, 边长, 压扁)，reflB = (不透明度, 淡没距离, 0, 0)
    func uniforms() -> (SIMD4<Float>, SIMD4<Float>)? {
        guard alpha > 0.001, image != nil, spec.side > 4 else { return nil }
        let a = alpha * alpha * (3 - 2 * alpha)
        return ([Float(spec.centerX), Float(spec.aboveFold), Float(spec.side), Float(max(0.2, spec.squash))],
                [a * Float(spec.strength), Float(max(10, spec.fade)), 0, 0])
    }
}
