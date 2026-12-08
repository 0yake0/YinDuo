import Foundation
import PondKit
if let dir = ProcessInfo.processInfo.environment["MATDUMP"] {
    let root = URL(fileURLWithPath: dir)
    for id in ["kohaku", "ogon", "showa", "ryukin", "tancho", "shusui", "butterfly", "bubbleeye"] {
        let sp = root.appendingPathComponent("\(id)/sprite.png")
        debugDumpFinMask(sprite: sp, headRight: ProcessInfo.processInfo.environment["GUESS"] == nil ? true : nil, to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("fin_\(id).png"))
    }
    exit(0)
}
import simd
import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers

// 离线渲染若干帧并导出 PNG，用来在 Mac 上直接看水的质感（不依赖模拟器/真机）。
// 用法：PondSnapshot <输出目录> [主题id] [宽pt] [高pt] [秒数]
let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath)
let themeID = args.count > 2 ? args[2] : "pebbles"
let W = args.count > 3 ? Double(args[3])! : 860
let H = args.count > 4 ? Double(args[4])! : 480
let seconds = args.count > 5 ? Double(args[5])! : 4.0
let scale = 2.0
var coverHandle: PondCoverAnimator?

let catalog = PondCatalog.load()
guard let theme = catalog.theme(themeID) else {
    print("没有主题 \(themeID)，可选：\(catalog.themes.map(\.id))"); exit(1)
}
guard let renderer = PondRenderer(colorFormat: .rgba8Unorm) else { print("Metal 不可用"); exit(1) }
var swapPrev: [Int: Bool] = [:]
var swapCount = 0
let scene = PondScene(theme: theme)
scene.resize(to: CGSize(width: W, height: H))
scene.setFish(theme.defaultFish.compactMap { catalog.species($0) })

// COVER=<图片路径>：0.3 秒起让封面沉到池底（看水底封面效果）；COVER_RECT=x,y,w,h（点）
if let cp = ProcessInfo.processInfo.environment["COVER"],
   let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: cp) as CFURL, nil),
   let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
    let n = (ProcessInfo.processInfo.environment["COVER_RECT"] ?? "").split(separator: ",").compactMap { Double($0) }
    let side = min(W, H) * 0.34
    let cover = PondCoverAnimator()
    cover.rect = n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
                              : CGRect(x: 24, y: 90, width: side, height: side)
    // CAPTION=<透明 PNG>：水底歌名图；CAPTION_RECT=x,y,w,h（点）
    if let capP = ProcessInfo.processInfo.environment["CAPTION"],
       let cs = CGImageSourceCreateWithURL(URL(fileURLWithPath: capP) as CFURL, nil),
       let capImg = CGImageSourceCreateImageAtIndex(cs, 0, nil) {
        let c = (ProcessInfo.processInfo.environment["CAPTION_RECT"] ?? "").split(separator: ",").compactMap { Double($0) }
        let cr = c.count == 4 ? CGRect(x: c[0], y: c[1], width: c[2], height: c[3])
                              : CGRect(x: cover.rect.maxX + 18, y: cover.rect.minY, width: 300, height: 90)
        cover.setContent(img, key: cp, caption: capImg, captionKey: capP, captionRect: cr)
    } else {
        cover.setImage(img, key: cp)
    }
    renderer.coverAnimator = cover
    coverHandle = cover
}

// REFL=<图片路径>：半折叠上半屏封面在水面（池子顶边）投倒影；REFL_SPEC=中心x,折痕上方距离,边长
var reflHandle: PondReflection?
if let rp = ProcessInfo.processInfo.environment["REFL"],
   let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: rp) as CFURL, nil),
   let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
    let n = (ProcessInfo.processInfo.environment["REFL_SPEC"] ?? "").split(separator: ",").compactMap { Double($0) }
    let r = PondReflection()
    r.spec = n.count >= 5 ? .init(centerX: n[0], aboveFold: n[1], side: n[2], strength: n[4], fade: n[3])
           : n.count >= 4 ? .init(centerX: n[0], aboveFold: n[1], side: n[2], fade: n[3])
           : n.count >= 3 ? .init(centerX: n[0], aboveFold: n[1], side: n[2])
                          : .init(centerX: W / 2, aboveFold: 210, side: 300)
    r.setImage(img, key: rp)
    r.wantShown = true
    renderer.reflection = r
    reflHandle = r
}

// GLARE=0.45：水面反光系数（默认 1 = 主题原样）
if let g = ProcessInfo.processInfo.environment["GLARE"].flatMap(Float.init) { renderer.surfaceGlare = g }
// COVER_STYLE=tile|glass（默认 glass）；TILT=roll,pitch（度，+roll = 右边往下，+pitch = 下沿往下）；FISH_SHEEN=0 关鱼体质感
renderer.coverGlass = ProcessInfo.processInfo.environment["COVER_STYLE"] != "tile"
if let t = ProcessInfo.processInfo.environment["TILT"]?.split(separator: ",").compactMap({ Float($0) }), t.count == 2 {
    renderer.glassTilt = SIMD2(t[0], t[1]) * .pi / 180
}
renderer.fishSheen = ProcessInfo.processInfo.environment["FISH_SHEEN"] != "0"
renderer.fishMaterialSync = true

let pw = Int(W * scale), ph = Int(H * scale)

let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: pw, height: ph, mipmapped: false)
d.usage = [.renderTarget, .shaderRead]
d.storageMode = .managed
let target = renderer.device.makeTexture(descriptor: d)!

func save(_ name: String) {
    let cb = renderer.makeCommandBuffer()!
    let blit = cb.makeBlitCommandEncoder()!
    blit.synchronize(resource: target)
    blit.endEncoding()
    cb.commit(); cb.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: pw * ph * 4)
    target.getBytes(&bytes, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
    let ctx = CGContext(data: &bytes, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let img = ctx.makeImage()!
    let url = outDir.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    print("写出 \(url.path)")
}

let fps = 60.0
let frames = Int(seconds * fps)
// 截图时刻（秒）：入水溅起、点鱼受惊、鱼吃字、结束
let shots: [Double] = (ProcessInfo.processInfo.environment["SHOTS"] ?? "0.98,1.35,1.6,4.5")
    .split(separator: ",").compactMap { Double($0) }
var dropped = false, touched = false
var gpuMs: [Double] = []
var maxBend: [Float] = Array(repeating: 0, count: scene.school.count)
var maxBendFlee: Float = 0
func bend(_ sp: [SIMD2<Float>]) -> Float {
    let a = sp[0] - sp[3], b = sp[sp.count - 4] - sp[sp.count - 1]
    let c = simd_dot(simd_normalize(a), simd_normalize(b))
    return acos(max(-1, min(1, c))) * 180 / .pi
}
for f in 0..<frames {
    let t = Double(f) / fps
    if t >= 0.3 { coverHandle?.wantShown = true }
    if !dropped && t > 0.5 {
        scene.drop(text: "月亮掉进池塘里")
        dropped = true
    }
    if !touched && t >= 1.2, let fish = scene.school.first {
        let m = fish.spine[FishAgent.nodes / 3]
        scene.touch(at: CGPoint(x: Double(m.x) + 6, y: Double(m.y) + 4))
        touched = true
        print(String(format: "点鱼 @ %.0f,%.0f", m.x, m.y))
    }
    scene.step(dt: 1 / fps)
    if ProcessInfo.processInfo.environment["SWAPCHK"] != nil {
        let fs = scene.school
        for i in 0..<fs.count { for j in (i + 1)..<fs.count {
            let r = (fs[i].length(in: scene.size) + fs[j].length(in: scene.size)) * 0.5
            guard simd_length(fs[i].position - fs[j].position) < r else { swapPrev[i * 64 + j] = nil; continue }
            let o = fs[i].depth < fs[j].depth
            if let p = swapPrev[i * 64 + j], p != o { swapCount += 1 }
            swapPrev[i * 64 + j] = o
        } }
    }
    for (i, fish) in scene.school.enumerated() {
        let b = bend(fish.renderSpine(in: [Float(W), Float(H)]))
        if fish.state == .flee { maxBendFlee = max(maxBendFlee, b) } else { maxBend[i] = max(maxBend[i], b) }
    }
    let cb = renderer.makeCommandBuffer()!
    renderer.encode(scene: scene, target: target, size: CGSize(width: W, height: H), dt: 1 / fps, commandBuffer: cb)
    cb.commit()
    cb.waitUntilCompleted()
    // 后半段（封面已落底、鱼在游）才计 GPU 时间：本机 GPU，只能比开/关的相对增量，不等于手机绝对值
    if t >= seconds * 0.5 { gpuMs.append((cb.gpuEndTime - cb.gpuStartTime) * 1000) }
    if shots.contains(where: { abs($0 - t) < 0.5 / fps }) || f == frames - 1 {
        save(String(format: "pond_%@_%.2f.png", themeID, t))
        let states = scene.school.map { f -> String in
            let near = scene.glyphs.map { simd_distance($0.position, f.spine[0]) }.min() ?? -1
            let tg = scene.glyphs.first(where: { $0.id == f.food })
            let td = tg.map { simd_distance($0.position, f.spine[0]) } ?? -1
            return String(format: "%@(v%.0f d%.0f t%.0f %@ L%.0f)", "\(f.state)", f.speed * sqrt(Float(W * H)), near, td, tg?.text ?? "-", f.length(in: [Float(W), Float(H)]))
        }.joined(separator: ",")
        print(String(format: "t=%.2f 字=%d 粒子=%d 鱼=", t, scene.glyphs.count, scene.particles.count) + states)
    }
}
print("最大全身弯角(°) 平时:", maxBend.map { Int($0) }, " 受惊:", Int(maxBendFlee))
if !gpuMs.isEmpty {
    let g = gpuMs.sorted()
    print(String(format: "GPU(本机) 帧均 %.3fms 中位 %.3fms p90 %.3fms（%d 帧）", g.reduce(0, +) / Double(g.count),
                 g[g.count / 2], g[min(g.count - 1, g.count * 9 / 10)], g.count))
}
if ProcessInfo.processInfo.environment["SWAPCHK"] != nil { print("叠着时换上下次数 = \(swapCount)") }
