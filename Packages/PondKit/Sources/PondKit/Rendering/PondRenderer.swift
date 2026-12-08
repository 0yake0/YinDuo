import CoreGraphics
import CoreText
import Foundation
import Metal
import MetalKit
import simd

/// Metal 渲染器：池底 → 焦散 → 鱼影/鱼 → 水下的字 → 水面（折射/反射/高光）→ 水面上的字。
/// 与 UI 无关：MTKView 每帧调用 `draw(scene:into:size:)`，离线截图工具也调用同一接口。
public final class PondRenderer {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let loader: MTKTextureLoader
    private let colorFormat: MTLPixelFormat

    private var simPipeline: MTLComputePipelineState!
    private var fieldPipeline: MTLComputePipelineState!
    private var fieldTexture: MTLTexture?
    private var causticPipeline: MTLRenderPipelineState!
    private var bedLitePipeline: MTLRenderPipelineState!
    private var causticTexture: MTLTexture?
    private var bedPipeline: MTLRenderPipelineState!
    private var surfacePipeline: MTLRenderPipelineState!
    private var fishPipeline: MTLRenderPipelineState!
    private var fishShadowPipeline: MTLRenderPipelineState!
    private var glyphPipeline: MTLRenderPipelineState!
    private var particlePipeline: MTLRenderPipelineState!

    private var simTextures: [MTLTexture] = []
    private var simIndex = 0
    private var simAccumulator: Double = 0
    /// 焦散流动时钟：平时 = 场景时间 × 0.7；有人声/中高频（beatGlow）时走得快一点（最多 +80%）。
    private var causticClock: Float = 0
    private var beatGlow: Float = 0
    private var underTexture: MTLTexture?

    private var bedTexture: MTLTexture?
    private var bedThemeKey: URL?
    private var bedAspect: Float = 1.5
    private var skyTexture: MTLTexture?
    private var skyKey: URL?
    private var placeholder: MTLTexture?
    private var fishTextures: [String: (MTLTexture, Float)] = [:]
    private var glyphCache = GlyphAtlas()

    /// 水底封面（PondController 持有、每帧在 encode 里推进）；nil = 不画
    public var coverAnimator: PondCoverAnimator?
    private var coverFrame: PondCoverFrame?
    /// 封面贴图按路径缓存（水底封面和水面倒影共用同一张，不重复建）
    private var coverTextures: [(key: String, tex: MTLTexture)] = []
    /// 水面倒影（PondController 持有、每帧推进）；nil = 不画
    public var reflection: PondReflection?
    /// 水底歌名贴图（按 captionKey 缓存，最多 2 张：当前 + 换歌交叉那一张）
    private var captionTextures: [(key: String, tex: MTLTexture)] = []
    /// 水面反光系数：天空倒影、菲涅尔、太阳高光统一乘它，焦散最亮那截也跟着收。1 = 主题原样。
    public var surfaceGlare: Float = 1
    /// 水底封面水波强度：0 = 封面整张只跟大波轻晃，1 = 跟池底一样被细波扭。默认 0.3。
    public var coverRipple: Float = 0.3
    /// 水底封面样式：true = 玻璃方块（默认），false = 水底瓷砖（旧样式）。两种共用同一套沉浮动画。
    public var coverGlass = true
    /// 实体 CD 盒（不透明）：顶面封面、四边书脊色
    public var coverSolid = false
    /// 玻璃方块的倾斜角（弧度）：x = roll（+ = 右边往下），y = pitch（+ = 靠屏幕下沿那边往下）。只转这块玻璃。
    public var glassTilt: SIMD2<Float> = .zero
    /// 鱼体质感（背部法线高光 + 鳍尾透光）
    public var fishSheen = true
    /// 离线出图用：质感贴图当场同步算（App 里走后台，不卡第一帧）
    public var fishMaterialSync = false
    /// 鱼体质感贴图：按 sprite 缓存；后台线程算好、渲染线程建纹理（算好之前用「平法线、无鳍」占位）
    private var fishMaterials: [String: MTLTexture] = [:]
    private var fishMaterialPending: Set<String> = []
    private let fishMaterialLock = NSLock()
    private var fishMaterialReady: [String: FishMaterial.Result] = [:]
    private var fishMaterialFlat: MTLTexture?

    /// 模拟网格单元（点）。越小越细腻，越耗 GPU。
    public var cellSize: Float = 4
    /// 省电：水面坡度/曲率按模拟格预算一次（池底和水面不再逐像素算噪声）
    public var fastField = true
    /// 水下那层（池底+焦散+鱼+沉字）的渲染分辨率占屏幕比例；水面折射会把它再糊一下，0.75 看不出
    public var underScale: Float = 1
    /// 焦散计算分辨率占屏幕比例（只在 fastField 时生效）
    public var causticScale: Float = 0.5
    private let simFormat: MTLPixelFormat

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), colorFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.colorFormat = colorFormat
        loader = MTKTextureLoader(device: device)
        simFormat = device.supports32BitFloatFiltering ? .rg32Float : .rg16Float
        do { try buildPipelines() } catch {
            NSLog("PondKit 着色器编译失败: \(error)")
            return nil
        }
    }

    private func buildPipelines() throws {
        let lib = try device.makeLibrary(source: PondShaderSource.source, options: nil)
        simPipeline = try device.makeComputePipelineState(function: lib.makeFunction(name: "pond_wave_step")!)
        fieldPipeline = try device.makeComputePipelineState(function: lib.makeFunction(name: "pond_field")!)
        /// keepAlpha：只混颜色不动 alpha（影子不该算进「鱼的覆盖度」遮罩）
        func pipe(_ v: String, _ f: String, blend: Bool, keepAlpha: Bool = false,
                  format: MTLPixelFormat? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            let a = d.colorAttachments[0]!
            a.pixelFormat = format ?? colorFormat
            if blend {
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = keepAlpha ? .zero : .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = keepAlpha ? .one : .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        causticPipeline = try pipe("pond_fullscreen", "pond_caustic", blend: false, format: .rg16Float)
        bedLitePipeline = try pipe("pond_fullscreen", "pond_bed_lite", blend: false)
        bedPipeline = try pipe("pond_fullscreen", "pond_bed", blend: false)
        surfacePipeline = try pipe("pond_fullscreen", "pond_surface", blend: false)
        fishPipeline = try pipe("pond_fish_vertex", "pond_fish_fragment", blend: true)
        fishShadowPipeline = try pipe("pond_fish_shadow_vertex", "pond_fish_shadow_fragment", blend: true, keepAlpha: true)
        glyphPipeline = try pipe("pond_glyph_vertex", "pond_glyph_fragment", blend: true)
        particlePipeline = try pipe("pond_particle_vertex", "pond_particle_fragment", blend: true)
        let pd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        placeholder = device.makeTexture(descriptor: pd)
        // 鱼体质感占位：法线朝上（0.5, 0.5）、不是鳍、高度 0
        fishMaterialFlat = device.makeTexture(descriptor: pd)
        var flat: [UInt8] = [128, 128, 0, 0]
        fishMaterialFlat?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &flat, bytesPerRow: 4)
    }

    // MARK: - 资源

    private func loadTexture(_ url: URL) -> MTLTexture? {
        try? loader.newTexture(URL: url, options: [
            .SRGB: false,
            .generateMipmaps: true,
            .allocateMipmaps: true,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue,
        ])
    }

    /// 封面贴图：同一张（key 相同）只建一次；带 mipmap，沉降时靠 mip 偏移做模糊
    private func prepareCover(_ f: PondCoverFrame?) -> MTLTexture? {
        guard let f, f.alpha > 0.001, let img = f.image else { return nil }
        return coverTexture(img, key: f.key)
    }

    /// 同一路径的封面只建一张贴图；最多留 3 张（水底当前 / 倒影当前 / 换歌交叉那一张）
    private func coverTexture(_ img: CGImage, key: String) -> MTLTexture? {
        if let i = coverTextures.firstIndex(where: { $0.key == key }) {
            let hit = coverTextures.remove(at: i)
            coverTextures.append(hit)
            return hit.tex
        }
        guard let t = try? loader.newTexture(cgImage: img, options: [
            .SRGB: false,
            .generateMipmaps: true,
            .allocateMipmaps: true,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue,
        ]) else { return nil }
        coverTextures.append((key, t))
        if coverTextures.count > 3 { coverTextures.removeFirst() }
        return t
    }

    /// 水底歌名贴图：同一行字只建一次；带 mipmap（接触暗影靠 mip 偏移做模糊）
    private func captionTexture(_ img: CGImage, key: String) -> MTLTexture? {
        if let i = captionTextures.firstIndex(where: { $0.key == key }) { return captionTextures[i].tex }
        guard let t = try? loader.newTexture(cgImage: img, options: [
            .SRGB: false,
            .generateMipmaps: true,
            .allocateMipmaps: true,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            .textureStorageMode: MTLStorageMode.private.rawValue,
        ]) else { return nil }
        captionTextures.append((key, t))
        if captionTextures.count > 2 { captionTextures.removeFirst() }
        return t
    }

    private var preparedThemeID: String?
    private func prepareTheme(_ theme: PondTheme) {
        // 每帧都会调：先比主题 id（字符串比较），别每帧拼文件 URL、查文件系统
        if preparedThemeID == theme.id, bedTexture != nil { return }
        preparedThemeID = theme.id
        guard bedThemeKey != theme.bedURL || skyKey != theme.skyURL || bedTexture == nil, let url = theme.bedURL else { return }
        bedTexture = loadTexture(url)
        bedThemeKey = url
        if let t = bedTexture { bedAspect = Float(t.width) / Float(max(t.height, 1)) }
        skyKey = theme.skyURL
        if let su = theme.skyURL, FileManager.default.fileExists(atPath: su.path) {
            skyTexture = loadTexture(su)
        } else {
            skyTexture = nil
        }
    }

    private func fishTexture(_ sp: FishSpecies) -> (MTLTexture, Float)? {
        // 缓存键用 id + 文件名（纯字符串），别每帧每条鱼拼 URL
        let key = sp.id + "|" + sp.sprite
        if let t = fishTextures[key] { return t }
        guard let url = sp.spriteURL, let tex = loadTexture(url) else { return nil }
        let entry = (tex, Float(tex.height) / Float(max(tex.width, 1)))
        fishTextures[key] = entry
        return entry
    }

    /// 鱼体质感贴图（同 sprite 一张）。第一次要的时候丢到后台算（约 20–30ms/张），算好之前返回平的占位图。
    private func fishMaterial(_ sp: FishSpecies) -> MTLTexture? {
        let key = sp.id + "|" + sp.sprite
        if let t = fishMaterials[key] { return t }
        fishMaterialLock.lock()
        let ready = fishMaterialReady.removeValue(forKey: key)
        fishMaterialLock.unlock()
        if let r = ready {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: r.width, height: r.height,
                                                             mipmapped: true)
            d.usage = .shaderRead
            if let tex = device.makeTexture(descriptor: d) {
                r.pixels.withUnsafeBytes {
                    tex.replace(region: MTLRegionMake2D(0, 0, r.width, r.height), mipmapLevel: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: r.width * 4)
                }
                if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                    blit.generateMipmaps(for: tex)
                    blit.endEncoding()
                    cb.commit()
                }
                fishMaterials[key] = tex
                return tex
            }
        }
        if fishMaterialSync, let url = sp.spriteURL, let r = FishMaterial.build(url: url, headRight: sp.headRight) {
            fishMaterialLock.lock(); fishMaterialReady[key] = r; fishMaterialLock.unlock()
            return fishMaterial(sp)
        }
        if !fishMaterialPending.contains(key), let url = sp.spriteURL {
            fishMaterialPending.insert(key)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let r = FishMaterial.build(url: url, headRight: sp.headRight) else { return }
                self?.fishMaterialLock.lock()
                self?.fishMaterialReady[key] = r
                self?.fishMaterialLock.unlock()
            }
        }
        return fishMaterialFlat
    }

    private func ensureSim(for size: SIMD2<Float>) {
        let w = max(16, Int(size.x / cellSize)), h = max(16, Int(size.y / cellSize))
        if let t = simTextures.first, t.width == w, t.height == h { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: simFormat, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        simTextures = (0..<2).compactMap { _ in device.makeTexture(descriptor: d) }
        // 清零
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            for t in simTextures {
                let bytes = w * h * (simFormat == .rg32Float ? 8 : 4)
                if let buf = device.makeBuffer(length: bytes, options: .storageModePrivate) {
                    blit.fill(buffer: buf, range: 0..<bytes, value: 0)
                    blit.copy(from: buf, sourceOffset: 0, sourceBytesPerRow: w * (simFormat == .rg32Float ? 8 : 4),
                              sourceBytesPerImage: bytes, sourceSize: MTLSize(width: w, height: h, depth: 1),
                              to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
                }
            }
            blit.endEncoding()
            cb.commit()
        }
    }

    private func ensureUnder(width: Int, height: Int) -> MTLTexture? {
        if let t = underTexture, t.width == width, t.height == height { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        underTexture = device.makeTexture(descriptor: d)
        return underTexture
    }

    // MARK: - 每帧

    /// - Parameters:
    ///   - target: 输出纹理（drawable 或离线纹理），像素尺寸。
    ///   - size: 池子的点尺寸（场景坐标系）。
    ///   - dt: 距上一帧秒数（用于推进波动模拟）。
    public func encode(scene: PondScene, target: MTLTexture, size: CGSize, dt: Double,
                       commandBuffer cb: MTLCommandBuffer) {
        let theme = scene.theme
        prepareTheme(theme)
        let s = SIMD2<Float>(Float(size.width), Float(size.height))
        ensureSim(for: s)
        let us = max(0.25, min(underScale, 1))
        guard simTextures.count == 2, let bed = bedTexture,
              let under = ensureUnder(width: max(1, Int(Float(target.width) * us)),
                                      height: max(1, Int(Float(target.height) * us))) else { return }

        // 0. 水底封面：推进沉/浮动画；刚落底这一帧在落点激起一圈涟漪（中心一个大坑 + 四边各一下）
        if let a = coverAnimator {
            if a.step(dt: Float(dt)) {
                let r = a.rect
                let c = SIMD2<Float>(Float(r.midX), Float(r.midY))
                let h = SIMD2<Float>(Float(r.width), Float(r.height)) * 0.5
                scene.pendingSplashes.append(.init(position: c, radius: Float(min(r.width, r.height)) * 0.32, strength: -9))
                for e in [SIMD2<Float>(-h.x, 0), [h.x, 0], [0, -h.y], [0, h.y]] {
                    scene.pendingSplashes.append(.init(position: c + e, radius: 10, strength: -5))
                }
            }
            coverFrame = a.frame(lightDir: theme.lightDirection)
        } else {
            coverFrame = nil
        }
        reflection?.step(dt: Float(dt))

        // 0.5 音乐：焦散亮纹的亮度和流速（beatGlow 已在场景里平滑过）
        beatGlow = max(0, min(1, scene.beatGlow))
        causticClock += Float(dt) * 0.7 * (1 + beatGlow * 0.8)
        if causticClock > 10_000 { causticClock -= 10_000 }

        // 1. 波动模拟：按 waveSpeed 固定步长推进，扰动注入第一步
        simAccumulator += dt * Double(theme.waveSpeed)
        var steps = Int(simAccumulator)
        simAccumulator -= Double(steps)
        steps = min(steps, 3)
        var splashes = scene.pendingSplashes.map { sp -> SimDrop in
            SimDrop(pos: sp.position / cellSize, radius: max(sp.radius / cellSize, 1.5), strength: sp.strength)
        }
        scene.pendingSplashes.removeAll()
        if steps == 0 && !splashes.isEmpty { steps = 1 }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(simPipeline)
            let w = simTextures[0].width, h = simTextures[0].height
            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)
            for i in 0..<steps {
                let src = simTextures[simIndex], dst = simTextures[1 - simIndex]
                enc.setTexture(src, index: 0)
                enc.setTexture(dst, index: 1)
                let batch = i == 0 ? Array(splashes.prefix(32)) : []
                // 音乐停了：1–2 秒内加大阻尼把节拍涟漪收平（waveCalm 0…1）
                let damping = theme.damping - (theme.damping - 0.95) * scene.waveCalm
                var params = SimParams(count: UInt32(batch.count), damping: damping, pad: .zero)
                enc.setBytes(&params, length: MemoryLayout<SimParams>.stride, index: 0)
                var dummy = SimDrop(pos: .zero, radius: 0, strength: 0)
                if batch.isEmpty {
                    enc.setBytes(&dummy, length: MemoryLayout<SimDrop>.stride, index: 1)
                } else {
                    batch.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                }
                enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                simIndex = 1 - simIndex
            }
            enc.endEncoding()
            splashes.removeAll()
        }
        let height = simTextures[simIndex]

        var u = makeUniforms(theme: theme, size: s, time: Float(scene.time), energy: scene.energy)
        let coverTex = prepareCover(coverFrame)
        if let f = coverFrame, coverTex != nil {
            u.coverRect = f.rect
            u.coverA = [f.alpha, f.radius, f.blur, f.lift]
            u.coverB = [f.shadow.x, f.shadow.y, f.bright, max(0, min(coverRipple, 1))]
            // 玻璃方块：倾斜角在这里软限位一次（Swift 侧已经限过，这里只防外部乱传）
            let lim: Float = 0.35
            u.glass = coverGlass ? [1, coverSolid ? 1 : 0, max(-lim, min(glassTilt.x, lim)), max(-lim, min(glassTilt.y, lim))] : .zero
        }
        // 水底歌名：跟封面同一套沉降；扭动幅度是封面的一半、焦散只吃 45%
        var capTex: MTLTexture? = nil
        if let f = coverFrame, coverTex != nil, let img = f.caption, f.captionAlpha > 0.001 {
            capTex = captionTexture(img, key: f.captionKey)
            if capTex != nil {
                u.capRect = f.captionRect
                u.capA = [f.captionAlpha, 0.5 * (1 + f.lift * 1.5), 0.45, 0]
            }
        }
        // 水面倒影：和水底封面同一张贴图（同一路径只建一次）
        var reflTex: MTLTexture? = nil
        if let r = reflection, let (a, b) = r.uniforms(), let img = r.image {
            reflTex = coverTexture(img, key: r.key)
            if reflTex != nil { u.reflA = a; u.reflB = b }
        }

        // 1.5 水面场：每格算一次坡度+曲率
        var field: MTLTexture? = nil
        if fastField {
            let w = height.width, h = height.height
            if fieldTexture?.width != w || fieldTexture?.height != h {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                fieldTexture = device.makeTexture(descriptor: d)
            }
            if let ft = fieldTexture, let enc = cb.makeComputeCommandEncoder() {
                enc.setComputePipelineState(fieldPipeline)
                enc.setTexture(height, index: 0)
                enc.setTexture(ft, index: 1)
                enc.setBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
                enc.dispatchThreadgroups(MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                enc.endEncoding()
                field = ft
            }
        }
        u.extra.z = field == nil ? 0 : 1

        // 1.6 焦散：半分辨率算一张 (cs, focus)
        var caus: MTLTexture? = nil
        if let field {
            let cw = max(1, Int(Float(under.width) * causticScale)), ch = max(1, Int(Float(under.height) * causticScale))
            if causticTexture?.width != cw || causticTexture?.height != ch {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: cw, height: ch, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                causticTexture = device.makeTexture(descriptor: d)
            }
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = causticTexture
            cp.colorAttachments[0].loadAction = .dontCare
            cp.colorAttachments[0].storeAction = .store
            if causticTexture != nil, let enc = cb.makeRenderCommandEncoder(descriptor: cp) {
                enc.setRenderPipelineState(causticPipeline)
                enc.setFragmentTexture(field, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                caus = causticTexture
            }
        }

        // 2. 水下：池底+焦散、鱼影、鱼、沉下去的字
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = under
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
            if let caus {
                enc.setRenderPipelineState(bedLitePipeline)
                enc.setFragmentTexture(bed, index: 0)
                enc.setFragmentTexture(caus, index: 1)
                enc.setFragmentTexture(field ?? height, index: 2)
            } else {
                enc.setRenderPipelineState(bedPipeline)
                enc.setFragmentTexture(bed, index: 0)
                enc.setFragmentTexture(height, index: 1)
                enc.setFragmentTexture(field ?? height, index: 2)
            }
            enc.setFragmentTexture(coverTex ?? placeholder, index: 3)
            enc.setFragmentTexture(capTex ?? placeholder, index: 4)
            enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // 刚入水的字在池底投影
            drawGlyphs(scene.glyphs.filter { $0.phase == .sinking && $0.depth < 0.35 },
                       shadow: true, enc: enc, u: &u, theme: theme)

            // 沉下去的字在鱼下面（更深）
            drawGlyphs(scene.glyphs.filter { $0.phase == .sinking && $0.depth > 0.5 },
                       shadow: false, enc: enc, u: &u, theme: theme)
            let fish = scene.school.compactMap { a -> (FishGPU, MTLTexture, MTLTexture?)? in
                guard let (tex, aspect) = fishTexture(a.species) else { return nil }
                return (fishGPU(a, aspect: aspect, size: s, theme: theme), tex, fishSheen ? fishMaterial(a.species) : nil)
            }
            let verts = (fishSegments + 1) * 2
            enc.setRenderPipelineState(fishShadowPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
            for (var inst, tex, _) in fish {
                enc.setVertexBytes(&inst, length: MemoryLayout<FishGPU>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: verts)
            }
            enc.setRenderPipelineState(fishPipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
            enc.setFragmentTexture(caus ?? placeholder, index: 1)
            for (var inst, tex, mat) in fish.sorted(by: { $0.0.b.x > $1.0.b.x }) {
                enc.setVertexBytes(&inst, length: MemoryLayout<FishGPU>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
                enc.setFragmentTexture(mat ?? placeholder, index: 2)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: verts)
            }
            drawGlyphs(scene.glyphs.filter { ($0.phase == .sinking && $0.depth <= 0.5) || $0.phase == .eaten },
                       shadow: false, enc: enc, u: &u, theme: theme)
            drawParticles(scene.particles.filter { $0.kind == .bubble }, enc: enc, u: &u)
            enc.endEncoding()
        }

        // 3. 水面：折射合成 + 水面上的字
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = target
        sp.colorAttachments[0].loadAction = .dontCare
        sp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(surfacePipeline)
            enc.setFragmentTexture(under, index: 0)
            enc.setFragmentTexture(height, index: 1)
            enc.setFragmentTexture(skyTexture ?? placeholder, index: 2)
            enc.setFragmentTexture(field ?? height, index: 3)
            enc.setFragmentTexture(reflTex ?? placeholder, index: 4)
            enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            drawParticles(scene.particles.filter { $0.kind == .foam }, enc: enc, u: &u)
            drawParticles(scene.particles.filter { $0.kind == .droplet }, enc: enc, u: &u)
            enc.endEncoding()
        }
    }

    public func makeCommandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    private func drawGlyphs(_ glyphs: [FloatingGlyph], shadow: Bool, enc: MTLRenderCommandEncoder,
                            u: inout PondUniforms, theme: PondTheme) {
        guard !glyphs.isEmpty else { return }
        enc.setRenderPipelineState(glyphPipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        let L = simd_normalize(theme.lightDirection)
        for g in glyphs where g.alpha > 0.01 {
            guard let tex = glyphCache.texture(for: g.text, fontSize: g.fontSize, font: g.font, device: device, queue: queue) else { continue }
            let bucket = Float(max(8, (Int(g.fontSize) + 3) / 4 * 4))
            let k = g.fontSize / bucket
            let w = Float(tex.width) / GlyphAtlas.scale * g.scale * k
            let h = Float(tex.height) / GlyphAtlas.scale * g.scale * k
            var pos = g.position
            var color = g.color
            var blur = g.depth * 3.2
            var alpha = g.alpha
            if shadow {
                // 落水前离水面越高影子越远越淡
                pos += SIMD2(-L.x, -L.y) * (6 + g.depth * 30) + [0, 6]
                color = [0, 0, 0, 0.3]
                blur = 3.2
                alpha *= 1 - g.depth / 0.35
            }
            var inst = GlyphInst(a: [pos.x, pos.y, w, h], b: [g.rotation, alpha, blur, shadow ? 0 : g.depth], color: color)
            enc.setVertexBytes(&inst, length: MemoryLayout<GlyphInst>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private let fishSegments = 40

    private func drawParticles(_ ps: [Particle], enc: MTLRenderCommandEncoder, u: inout PondUniforms) {
        guard !ps.isEmpty else { return }
        var data = ps.map { p in
            PartGPU(a: [p.position.x, p.position.y, p.radius, Float(p.kind.rawValue)],
                    b: [min(p.age / max(p.life, 1e-3), 1), p.z, p.seed, 0])
        }
        enc.setRenderPipelineState(particlePipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        enc.setFragmentTexture(skyTexture ?? placeholder, index: 0)
        let bytes = data.count * MemoryLayout<PartGPU>.stride
        if bytes <= 4096 {
            enc.setVertexBytes(&data, length: bytes, index: 1)
        } else if let buf = device.makeBuffer(bytes: &data, length: bytes, options: .storageModeShared) {
            enc.setVertexBuffer(buf, offset: 0, index: 1)
        }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: data.count)
    }

    private func fishGPU(_ a: FishAgent, aspect: Float, size: SIMD2<Float>, theme: PondTheme) -> FishGPU {
        let L = a.length(in: size)
        let depth = a.depth
        let lightDir = simd_normalize(theme.lightDirection)
        // 离池底越高（越浅），影子离鱼越远
        let lift = (1 - depth) * theme.fishDepth
        let shadowOffset = SIMD2(-lightDir.x, -lightDir.y) * L * (0.05 + 0.22 * lift) + SIMD2(0, L * 0.06 * lift)
        let mid = a.spine[FishAgent.nodes / 2]
        let alpha = min(1, max(0, edgeFade(mid, size: size, margin: L * 0.4)))
        let spine = a.renderSpine(in: size)
        var g = FishGPU()
        g.a = [L, L * aspect, a.species.headRight ? 1 : -1, alpha]
        g.b = [depth, a.gulp, shadowOffset.x, shadowOffset.y]
        // 转弯时鱼身往弯内侧倾（真鱼转弯会侧身），角速度越大倾得越多，最多约 26°
        let bank = max(-1, min(1, a.angularVelocity / 2.4)) * 0.45
        // 游得越慢越「停」：停下时胸鳍轻轻划水、鳃盖一张一合
        let rest = max(0, min(1, 1 - a.speed / max(a.cruise * 0.7, 1e-4)))
        g.c = [bank, rest, a.wanderSeed, 0]
        withUnsafeMutableBytes(of: &g.spine) { raw in
            let p = raw.bindMemory(to: SIMD2<Float>.self)
            for i in 0..<FishAgent.nodes { p[i] = spine[i] }
        }
        return g
    }

    private func edgeFade(_ p: SIMD2<Float>, size: SIMD2<Float>, margin: Float) -> Float {
        let d = min(min(p.x, size.x - p.x), min(p.y, size.y - p.y))
        return (d + margin) / margin
    }

    private func makeUniforms(theme t: PondTheme, size s: SIMD2<Float>, time: Float, energy: Float) -> PondUniforms {
        // 池底等比铺满（aspect fill）后再按 bedScale 放大
        let va = s.x / s.y
        var scale: SIMD2<Float> = va > bedAspect ? [1, bedAspect / va] : [va / bedAspect, 1]
        scale /= max(t.bedScale, 0.1)
        var offset = (SIMD2<Float>(1, 1) - scale) * 0.5
        if t.bedAlign == "top" { offset.y = 0 }
        return PondUniforms(
            u0: [s.x, s.y, time, t.refraction],
            tint: SIMD4(t.waterTint, t.caustics),
            deep: SIMD4(t.deepColor, t.causticScale),
            skyTop: SIMD4(t.skyTop, t.specular),
            skyBottom: SIMD4(t.skyBottom, t.edgeShadow),
            light: SIMD4(t.lightColor, t.brightness),
            lightDir: SIMD4(t.lightDirection, t.breeze),
            bedXform: SIMD4(lowHalf: scale, highHalf: offset),
            misc: [1 / Float(simTextures.first?.width ?? 1), 1 / Float(simTextures.first?.height ?? 1), energy, cellSize],
            extra: [t.reflection, skyTexture == nil ? 0 : 1, 0, t.night],
            coverRect: .zero, coverA: .zero, coverB: .zero, reflA: .zero, reflB: .zero,
            beat: [beatGlow, causticClock, 0, 0],
            look: [max(0, min(surfaceGlare, 1.5)), fishSheen ? 1 : 0, 0, 0])
    }
}

// MARK: - GPU 结构体（与 Metal 一一对应）

struct PondUniforms {
    var u0: SIMD4<Float>
    var tint: SIMD4<Float>
    var deep: SIMD4<Float>
    var skyTop: SIMD4<Float>
    var skyBottom: SIMD4<Float>
    var light: SIMD4<Float>
    var lightDir: SIMD4<Float>
    var bedXform: SIMD4<Float>
    var misc: SIMD4<Float>
    var extra: SIMD4<Float>
    var coverRect: SIMD4<Float>
    var coverA: SIMD4<Float>
    var coverB: SIMD4<Float>
    var reflA: SIMD4<Float>
    var reflB: SIMD4<Float>
    var beat: SIMD4<Float> = .zero
    var capRect: SIMD4<Float> = .zero
    var capA: SIMD4<Float> = .zero
    var look: SIMD4<Float> = [1, 0, 0, 0]
    /// 水底封面样式(1 = 玻璃方块), 0, roll, pitch（弧度）
    var glass: SIMD4<Float> = .zero
}

/// 水底封面一帧的参数（点坐标，池子视图坐标系）。
struct PondCoverFrame {
    var image: CGImage?
    var key: String
    /// 中心 xy + 半宽高 zw
    var rect: SIMD4<Float>
    var alpha: Float
    var radius: Float
    /// mip 偏移（越大越糊）
    var blur: Float
    /// 0 = 落定在池底，1 = 刚入水（影子远、边缘糊）
    var lift: Float
    var shadow: SIMD2<Float>
    var bright: Float
    /// 水底歌名（nil = 不画）：中心 xy + 半宽高 zw，透明度
    var caption: CGImage? = nil
    var captionKey: String = ""
    var captionRect: SIMD4<Float> = .zero
    var captionAlpha: Float = 0
}

struct SimDrop { var pos: SIMD2<Float>; var radius: Float; var strength: Float }
struct SimParams { var count: UInt32; var damping: Float; var pad: SIMD2<Float> }
struct FishGPU {
    var a: SIMD4<Float> = .zero
    var b: SIMD4<Float> = .zero
    var c: SIMD4<Float> = .zero   // 侧身角(弧度,+左倾), 静止程度 0–1, 鳍相位种子, 0
    var spine: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
                SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}
struct PartGPU { var a: SIMD4<Float>; var b: SIMD4<Float> }
struct GlyphInst { var a: SIMD4<Float>; var b: SIMD4<Float>; var color: SIMD4<Float> }

// MARK: - 字形纹理

/// 每个字一张小纹理（带 mipmap，沉底时用 mip 偏移做模糊）。
struct GlyphAtlas {
    static let scale: Float = 2.5
    private var cache: [String: MTLTexture] = [:]
    var fontName = "PingFangSC-Semibold"

    mutating func texture(for text: String, fontSize: Float, font fontOverride: String? = nil,
                          device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        let name = fontOverride ?? fontName
        // 字号按 4pt 分档，避免每个字号都建一张纹理
        let bucket = max(8, (Int(fontSize) + 3) / 4 * 4)
        let key = "\(text)#\(bucket)#\(name)"
        if let t = cache[key] { return t }
        let px = CGFloat(Float(bucket) * Self.scale)
        let font = CTFontCreateWithName(name as CFString, px, nil)
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let pad = px * 0.35
        let w = Int(ceil(max(bounds.width, px * 0.5) + pad * 2))
        let h = Int(ceil(px * 1.0 + pad * 2))
        let pw = 1 << Int(ceil(log2(Double(max(w, h)))))   // 方形 2 的幂，mip 更干净
        guard let ctx = CGContext(data: nil, width: pw, height: pw, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.setShouldAntialias(true)
        let x = (CGFloat(pw) - bounds.width) / 2 - bounds.minX
        let y = (CGFloat(pw) - bounds.height) / 2 - bounds.minY
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        guard let data = ctx.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: pw, height: pw, mipmapped: true)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        // CGBitmapContext 的内存首行就是图像顶行，直接上传即可
        let rowBytes = pw * 4
        tex.replace(region: MTLRegionMake2D(0, 0, pw, pw), mipmapLevel: 0, withBytes: data, bytesPerRow: rowBytes)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
        }
        if cache.count > 400 { cache.removeAll() }
        cache[key] = tex
        return tex
    }
}
