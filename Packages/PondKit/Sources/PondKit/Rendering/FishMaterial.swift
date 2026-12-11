import CoreGraphics
import Foundation
import ImageIO

/// 鱼体质感贴图（加载 sprite 时预算一次，不每帧现算）：
/// - r g：背部法线 xy（编码到 0…1；z 由 xy 推出）——鱼身中线高、两侧低的「背部隆起」+ sprite 亮度梯度的鳞片微凹凸
/// - b  ：鳍/尾的「薄」程度 0…1（1 = 鳍膜，半透明、透光）
/// - a  ：高度 0…1（背部隆起，着色器拿来压一点两侧的暗）
///
/// 鳍怎么认（素材约定：俯视、鱼身横放、居中）：逐列量鱼身半宽，做形态学开运算削掉胸鳍那种窄鼓包，得到
/// 「鱼身轮廓」；尾柄（后段最细处）往后整片算尾鳍。在鱼体内、超出鱼身轮廓的部分 = 鳍膜。
enum FishMaterial {
    struct Result {
        var width: Int
        var height: Int
        /// RGBA8，首行 = 图像顶行（和 MTKTextureLoader 读 sprite 的方向一致）
        var pixels: [UInt8]
    }

    static func build(url: URL, headRight: Bool? = nil) -> Result? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return build(image: img, headRight: headRight)
    }

    /// headRight：素材头朝哪边（fish.json 里写的）。不传才按半宽猜——金鱼尾巴摊开比身子还宽，猜会反，
    /// 头被当成尾鳍算成半透明的鳍膜。
    static func build(image img: CGImage, headRight hr: Bool? = nil) -> Result? {
        let W = img.width, H = img.height
        guard W > 8, H > 8 else { return nil }
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        guard let ctx = CGContext(data: &rgba, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        let N = W * H
        var alpha = [Float](repeating: 0, count: N)
        var lum = [Float](repeating: 0, count: N)
        rgba.withUnsafeBufferPointer { p in
            for i in 0..<N {
                let a = Float(p[i * 4 + 3]) / 255
                alpha[i] = a
                if a > 0.01 {
                    // 预乘 → 直通，再取亮度
                    let r = Float(p[i * 4]) / 255 / a, g = Float(p[i * 4 + 1]) / 255 / a, b = Float(p[i * 4 + 2]) / 255 / a
                    lum[i] = 0.299 * r + 0.587 * g + 0.114 * b
                }
            }
        }

        // 1. 鱼身中线（alpha 加权的重心行）和每一列的半宽：从中线往上下走，到透明为止
        var sy: Float = 0, sa: Float = 0
        for y in 0..<H { for x in 0..<W { let a = alpha[y * W + x]; sy += Float(y) * a; sa += a } }
        let cy = Int(sy / max(sa, 1))
        var hw = [Float](repeating: 0, count: W)
        for x in 0..<W where alpha[cy * W + x] > 0.5 {
            var t = cy, b = cy
            while t > 0 && alpha[(t - 1) * W + x] > 0.5 { t -= 1 }
            while b < H - 1 && alpha[(b + 1) * W + x] > 0.5 { b += 1 }
            hw[x] = Float(max(cy - t, b - cy))
        }
        // 2. 鱼身轮廓 = 半宽曲线做形态学开运算（先取窗内最小再取最大）：胸鳍那种「窄而突出」的鼓包被削掉
        let win = max(8, W * 16 / 100)
        let env0 = slideMax(slideMin(hw, win), win)
        // 3. 尾柄：后 45% 里半宽最细的那一列；往后（尾鳍）全算鳍，往前按开运算后的轮廓
        let leftSum: Float = (0..<W / 2).reduce(Float(0)) { sum, x in sum + hw[x] }
        let rightSum: Float = (W / 2..<W).reduce(Float(0)) { sum, x in sum + hw[x] }
        let headRight: Bool = hr ?? (leftSum < rightSum)
        let lo = W * 5 / 100, hi = W * 45 / 100
        var xp = headRight ? lo : W - 1 - lo
        var best = Float.greatestFiniteMagnitude
        for k in lo..<hi {
            let x = headRight ? k : W - 1 - k
            if hw[x] > 1 && hw[x] < best { best = hw[x]; xp = x }
        }
        let blend = Float(W) * 0.035
        var env = env0
        for x in 0..<W {
            let toward = headRight ? Float(x - xp) : Float(xp - x)     // > 0 = 往头那边
            env[x] *= smooth(-blend * 0.4, blend, toward)
        }
        env = smooth1D(smooth1D(env, max(2, W / 80)), max(2, W / 80))   // 逐列量的半宽有台阶 → 糊开，不然法线出竖条纹
        // 4. 鳍 = 在鱼体内但超出鱼身轮廓的部分；高度 = 鱼身按圆截面隆起（中线高、两侧低），鳍膜几乎是平的
        var fin = [Float](repeating: 0, count: N)
        var hgt = [Float](repeating: 0, count: N)
        let lumBlur = boxBlur(lum, W, H, radius: 1)
        for y in 0..<H {
            let dy = Float(abs(y - cy))
            for x in 0..<W {
                let i = y * W + x
                guard alpha[i] > 0.02 else { continue }
                let e = env[x]
                fin[i] = e < 2 ? 1 : smooth(e - 2, e + 8, dy)
                let s = e > 1 ? min(dy / e, 1) : 1
                let dome = sqrt(max(0, 1 - s * s)) * e * 1.6
                hgt[i] = dome * (1 - fin[i]) + lumBlur[i] * 2.4
            }
        }
        fin = boxBlur(fin, W, H, radius: 3)
        hgt = boxBlur(hgt, W, H, radius: 2)
        // 真鱼的鳍根部厚、不透，越往鳍尖越薄越透：按离鱼身轮廓的距离把鳍值从 0.3 渐变到 1
        // （金鱼尾比身子还大，整片同样透明会像一块玻璃片）
        let reach = Float(max(H / 2 - 1, 1))
        for y in 0..<H {
            let dy = Float(abs(y - cy))
            for x in 0..<W {
                let i = y * W + x
                guard fin[i] > 0.001 else { continue }
                let along = headRight ? Float(xp - x) : Float(x - xp)          // 尾鳍：往尾巴方向离尾柄多远
                let side = dy - env[x]                                          // 胸鳍/背鳍：离身体边多远
                let d = max(max(along, 0) / (Float(W) * 0.30), max(side, 0) / (reach * 0.55))
                fin[i] *= 0.3 + 0.7 * min(1, max(0, d))
            }
        }

        // 5. 法线（中心差分），编码进 RGBA8
        var out = [UInt8](repeating: 0, count: N * 4)
        let hmax = max(hgt.max() ?? 1, 1)
        for y in 0..<H {
            for x in 0..<W {
                let i = y * W + x
                let xl = max(x - 1, 0), xr = min(x + 1, W - 1), yu = max(y - 1, 0), yd = min(y + 1, H - 1)
                let gx = (hgt[y * W + xr] - hgt[y * W + xl]) * 0.5
                let gy = (hgt[yd * W + x] - hgt[yu * W + x]) * 0.5
                var nx = -gx, ny = -gy
                let nz: Float = 1
                let l = sqrt(nx * nx + ny * ny + nz * nz)
                nx /= l; ny /= l
                out[i * 4] = UInt8(max(0, min(255, (nx * 0.5 + 0.5) * 255 + 0.5)))
                out[i * 4 + 1] = UInt8(max(0, min(255, (ny * 0.5 + 0.5) * 255 + 0.5)))
                out[i * 4 + 2] = UInt8(max(0, min(255, fin[i] * 255 + 0.5)))
                out[i * 4 + 3] = UInt8(max(0, min(255, hgt[i] / hmax * 255 + 0.5)))
            }
        }
        // 透明区往外扩一圈（mip 糊的时候边缘不掺进「平法线、零鳍」）
        dilateOutside(&out, alpha: alpha, W, H, passes: 6)
        return Result(width: W, height: H, pixels: out)
    }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func smooth1D(_ a: [Float], _ r: Int) -> [Float] {
        a.indices.map { i in
            let lo = max(0, i - r), hi = min(a.count - 1, i + r)
            return a[lo...hi].reduce(0, +) / Float(hi - lo + 1)
        }
    }

    /// 滑动窗口最小 / 最大（窗口居中，宽 win）
    private static func slideMin(_ a: [Float], _ win: Int) -> [Float] {
        let r = win / 2
        return a.indices.map { i in a[max(0, i - r)...min(a.count - 1, i + r)].min() ?? 0 }
    }
    private static func slideMax(_ a: [Float], _ win: Int) -> [Float] {
        let r = win / 2
        return a.indices.map { i in a[max(0, i - r)...min(a.count - 1, i + r)].max() ?? 0 }
    }

    private static func boxBlur(_ a: [Float], _ W: Int, _ H: Int, radius r: Int) -> [Float] {
        guard r > 0 else { return a }
        var tmp = [Float](repeating: 0, count: a.count)
        var out = [Float](repeating: 0, count: a.count)
        let k = 1 / Float(2 * r + 1)
        a.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<H {
                    var s: Float = 0
                    for x in -r...r { s += src[y * W + max(0, min(W - 1, x))] }
                    for x in 0..<W {
                        t[y * W + x] = s * k
                        s += src[y * W + min(W - 1, x + r + 1)] - src[y * W + max(0, x - r)]
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for x in 0..<W {
                    var s: Float = 0
                    for y in -r...r { s += t[max(0, min(H - 1, y)) * W + x] }
                    for y in 0..<H {
                        o[y * W + x] = s * k
                        s += t[min(H - 1, y + r + 1) * W + x] - t[max(0, y - r) * W + x]
                    }
                }
            }
        }
        return out
    }

    private static func dilateOutside(_ px: inout [UInt8], alpha: [Float], _ W: Int, _ H: Int, passes: Int) {
        var filled = alpha.map { $0 > 0.02 }
        for _ in 0..<passes {
            var next = filled
            for y in 0..<H {
                for x in 0..<W where !filled[y * W + x] {
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, xx < W, yy >= 0, yy < H, filled[yy * W + xx] else { continue }
                        let s = (yy * W + xx) * 4, d = (y * W + x) * 4
                        px[d] = px[s]; px[d + 1] = px[s + 1]; px[d + 2] = px[s + 2]; px[d + 3] = px[s + 3]
                        next[y * W + x] = true
                        break
                    }
                }
            }
            filled = next
        }
    }
}

/// 调试：把某张鱼图的「鳍膜」通道导出成灰度 PNG（白 = 算成半透明鳍）。PondSnapshot 的 MATDUMP 用。
public func debugDumpFinMask(sprite: URL, headRight: Bool?, to out: URL) {
    guard let r = FishMaterial.build(url: sprite, headRight: headRight) else { return }
    var g = [UInt8](repeating: 0, count: r.width * r.height)
    for i in 0..<g.count { g[i] = r.pixels[i * 4 + 2] }
    guard let ctx = CGContext(data: &g, width: r.width, height: r.height, bitsPerComponent: 8, bytesPerRow: r.width,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
          let img = ctx.makeImage(),
          let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
}
