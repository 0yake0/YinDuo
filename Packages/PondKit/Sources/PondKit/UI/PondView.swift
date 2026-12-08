#if canImport(UIKit)
import MetalKit
import SwiftUI
import UIKit

/// 对外的控制柄：换主题、换鱼、丢歌词、喂音频能量。
/// 不是 ObservableObject —— 高频数据不走 SwiftUI 状态，避免整棵视图树每帧重算。
@MainActor
public final class PondController {
    public let catalog: PondCatalog
    let scene: PondScene
    public private(set) var themeID: String
    public private(set) var fishIDs: [String]

    public init(catalog: PondCatalog = .load(), theme: String? = nil, fish: [String]? = nil) {
        self.catalog = catalog
        let t = theme.flatMap { catalog.theme($0) } ?? catalog.themes.first ?? PondTheme(id: "empty", name: "空")
        themeID = t.id
        baseTheme = t
        scene = PondScene(theme: t, seed: UInt64(Date().timeIntervalSince1970))
        let ids = fish ?? t.defaultFish
        fishIDs = ids
        scene.setFish(ids.compactMap { catalog.species($0) })
    }

    public func setTheme(_ id: String) {
        guard let t = catalog.theme(id) else { return }
        themeID = id
        baseTheme = t
        let tinted = t.moodTinted(mood.shown, mood.level)
        scene.setTheme(sleepLevel > 0 ? Self.sleepLook(tinted, sleepLevel) : tinted)
    }

    // MARK: 睡眠模式

    /// 睡眠程度目标：0 正常 … 1 睡眠（池底压黑、琥珀暖光、鱼慢游、涟漪变弱）。
    /// 设了以后渲染器逐帧缓动过去（约 3 秒），不会突然变暗/变亮。
    /// 只要 > 0：帧率锁 `sleepFPS`、分辨率降到 1x。
    public var sleepTarget: Float = 0 { didSet { view?.applySleepPower() } }
    /// 睡眠时锁定的帧率（15…20）。
    public var sleepFPS = 15 { didSet { view?.applySleepPower() } }
    /// 整个鱼池不画、显示链路暂停（半折叠睡眠的下半屏 / 定时到点全黑后）。上面要自己盖黑。
    public var blackout = false { didSet { view?.applySleepPower() } }
    /// 当前实际睡眠程度（缓动中）。
    public private(set) var sleepLevel: Float = 0
    /// 睡眠亮度 0…1（直接在着色器里压：池底、鱼、倒影、高光一起按比例暗，不用再叠黑色遮罩合成）。
    /// 到点后从睡眠亮度慢慢降到 0。
    public var sleepDim: Float = 0.15 { didSet { sleepDirty = true } }
    private var sleepDirty = false
    private var baseTheme: PondTheme
    weak var view: PondMTKView?

    /// 逐帧把 sleepLevel 缓向 sleepTarget、情绪染色缓向 moodTint；变了就重算主题参数（主题 id 不变，不重新加载贴图）。
    func stepSleep(dt: Double) {
        let moodMoving = mood.step(dt: dt)
        guard sleepLevel != sleepTarget || sleepDirty || moodMoving else { return }
        sleepDirty = false
        let k = Float(min(1, dt * 1.1))
        sleepLevel += (sleepTarget - sleepLevel) * k
        if abs(sleepLevel - sleepTarget) < 0.004 { sleepLevel = sleepTarget }
        let tinted = baseTheme.moodTinted(mood.shown, mood.level)
        scene.setTheme(sleepLevel > 0 ? Self.sleepLook(tinted, sleepLevel, dim: sleepDim) : tinted)
    }

    // MARK: 听歌模式染色（核心在 Catalog/PondMood.swift）

    /// 听歌模式主色（0…1 RGB）。设了就把水色 / 焦散 / 池壁轻轻染过去（约 1.5 秒缓入），nil = 恢复主题原色。
    public var moodTint: SIMD3<Float>? {
        get { mood.color }
        set { mood.set(newValue) }
    }
    /// 染色强度上限（0…1），默认 0.35。
    public var moodStrength: Float {
        get { mood.strength }
        set { mood.strength = max(0, min(1, newValue)); sleepDirty = true }
    }
    /// 当前实际染色程度（缓动中）。
    public var moodLevel: Float { mood.level }
    private var mood = PondMoodFade()

    /// 睡眠外观：光变成暗琥珀（蓝通道压到 ~30%）、池底和池壁压黑、倒影/高光/焦散几乎关掉、细涟漪变少，
    /// 整体再乘睡眠亮度 dim。k = 0 原样，1 = 完全睡眠。
    public static func sleepLook(_ t: PondTheme, _ k: Float, dim: Float = 1) -> PondTheme {
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a + (b - a) * k }
        func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * k }
        let d = max(0, min(1, dim))
        var n = t
        n.lightColor = mix(t.lightColor, [0.40, 0.23, 0.08])
        n.waterTint = mix(t.waterTint, [1.0, 0.66, 0.30])
        n.deepColor = mix(t.deepColor, [0.012, 0.006, 0] * d)
        n.skyTop = mix(t.skyTop, [0.22, 0.12, 0.04] * d)
        n.skyBottom = mix(t.skyBottom, [0.02, 0.01, 0] * d)
        n.reflection = mix(t.reflection, t.reflection * 0.1 * d)
        n.specular = mix(t.specular, t.specular * 0.12 * d)
        n.caustics = mix(t.caustics, t.caustics * 0.35)
        n.edgeShadow = mix(t.edgeShadow, max(t.edgeShadow, 0.95))
        n.brightness = mix(t.brightness, t.brightness * d)
        n.ambientRipples = mix(t.ambientRipples, t.ambientRipples * 0.3)
        n.breeze = mix(t.breeze, t.breeze * 0.3)
        n.refraction = mix(t.refraction, t.refraction * 0.6)
        n.night = k
        return n
    }

    public func setFish(_ ids: [String]) {
        fishIDs = ids
        scene.setFish(ids.compactMap { catalog.species($0) })
    }

    /// 一行歌词唱完 → 字掉进池子。`origins` 传字在屏幕上的 x（点）可以让字"垂直落下"。
    public func drop(_ text: String, origins: [CGFloat] = [], fontSize: Float = 34, font: String? = nil) {
        scene.drop(text: text, origins: origins, fontSize: fontSize, font: font)
    }

    /// 一个字从空中落到池子 `point`（池子视图坐标，点）这一刻调用：溅水花，然后入水下沉。
    public func land(_ text: String, at point: CGPoint, fontSize: Float, font: String? = nil,
                     color: SIMD4<Float> = [1, 1, 1, 1], rotation: Float = 0) {
        guard !suspended else { return }
        scene.land(text: text, at: point, fontSize: fontSize, color: color, font: font, rotation: rotation)
    }

    /// 当前主题的天空图（上半屏天空背景可复用）。
    public var skyURL: URL? { scene.theme.skyURL }
    /// 当前主题目录。
    public var themeURL: URL? { scene.theme.baseURL }

    /// 池子里还有没有正在发生的事（字、水花），渲染器据此在 60 / 30 帧之间切换。
    /// 有字在水里/有水花时才要 60 帧；只是跟着音乐起伏的涟漪 30 帧就够（放歌时一直有音量，算它会整首歌满帧跑）
    var isBusy: Bool {
        !scene.glyphs.isEmpty || !scene.particles.isEmpty || cover.animating || reflection.animating
    }
    /// App 进后台：鱼池不画、不收落字（回前台不会一下子补落满屏的字）
    public var suspended = false

    /// 池子里的事件（字入水 / 点水 / 划水 / 鱼吃字），给音效用。主线程同步回调，别做重活。
    public var onEvent: ((PondEvent) -> Void)? {
        get { scene.onEvent }
        set { scene.onEvent = newValue }
    }

    public func splash(at p: CGPoint, strength: Float = 1) { scene.touch(at: p, strength: strength) }
    /// 手指在水面划过（和直接在池子上拖动一样：连续小扰动 + 吓鱼）。盖在池子上的透明手势层转发用。
    public func stir(at p: CGPoint) { scene.drag(at: p) }

    // MARK: 水底封面

    /// 水底封面的动画状态（渲染器每帧推进）。
    public let cover = PondCoverAnimator()

    /// 让专辑封面沉到池底 / 浮起来。
    /// - url: 封面文件（读进来缩到 ≤512px、裁成正方形，按路径缓存；换歌时旧的先浮走、新的再沉下）
    /// - rect: 落点（池子视图坐标，点）；cornerRadius 圆角
    /// - shown: true = 沉下去躺在池底；false = 浮起淡出
    public func setCover(_ url: URL?, rect: CGRect, cornerRadius: CGFloat = 14, shown: Bool) {
        cover.rect = rect
        cover.cornerRadius = cornerRadius
        cover.wantShown = shown && url != nil
        if shown { idleKick() }
        let req = cover.nextRequest()
        guard let url else { return }
        let key = url.path
        if key == cover.currentKey && !cover.hasPendingSwap { return }
        loadCoverImage(url) { [weak self] img in self?.cover.deliverImage(req, image: img, key: key) }
    }

    /// 水底封面 + 封面旁边沉一行歌名歌手（App 侧画好的立体字图，预乘 alpha）。
    /// 封面或歌名任何一个变了（换歌）：旧的一起浮走、新的一起沉下；只是落点变了（盖板推它、转屏）：贴着池底滑过去。
    /// - caption: 字图（nil = 不画字）；captionKey 认字用（歌名+歌手+字体+宽度）；captionRect 落点（池子坐标，点）
    /// - captionShown: false = 字淡掉、封面留着（歌词盖板拉开、盖板上已有歌名时）
    public func setCover(_ url: URL?, rect: CGRect, cornerRadius: CGFloat = 14, shown: Bool,
                         caption: CGImage?, captionKey: String, captionRect: CGRect, captionShown: Bool = true) {
        cover.rect = rect
        cover.cornerRadius = cornerRadius
        cover.wantShown = shown && url != nil
        cover.captionShown = captionShown
        idleKick()
        // 领号：之前还没回来的读图作废（进出后台时排版会连变几次，晚回来的旧字图/旧落点不能盖掉新的）
        let req = cover.nextRequest()
        guard let url else { return }
        let key = url.path
        if cover.isShowing(key: key, captionKey: captionKey) {
            cover.moveCaption(captionRect)
            return
        }
        loadCoverImage(url) { [weak self] img in
            self?.cover.deliver(req, image: img, key: key, caption: caption, captionKey: captionKey, captionRect: captionRect)
        }
    }

    /// 水面反光系数（天空倒影 / 菲涅尔 / 太阳高光一起乘，焦散最亮处跟着收）：1 = 主题原样，默认 1。
    public var surfaceGlare: Float = 1 { didSet { idleKick() } }

    /// 水底封面水波强度（0 稳 … 1 原样扭），默认 0.3。
    public var coverRipple: Float = 0.3 { didSet { idleKick() } }

    /// 水底封面样式：true = 玻璃方块（默认），false = 水底瓷砖。
    public var coverGlass = true { didSet { if coverGlass != oldValue { idleKick() } } }
    /// 水底封面画成不透明的实体 CD 盒（顶面是封面、四边是书脊色），要和 coverGlass 一起开。
    public var coverSolid = false { didSet { if coverSolid != oldValue { idleKick() } } }
    /// 鱼体质感（背部法线高光 + 鳍尾透光），默认开。
    public var fishSheen = true { didSet { if fishSheen != oldValue { idleKick() } } }
    /// 玻璃方块倾斜（弧度）：x = roll（+ = 右边往下），y = pitch（+ = 屏幕下沿那边往下）。只转这块玻璃。
    /// 陀螺仪 30Hz 往这写；不进 isBusy（不把鱼池顶到 60 帧），只有离上次叫醒超过约 1.5° 才 idleKick 一次。
    public var glassTilt: SIMD2<Float> = .zero {
        didSet {
            let d = glassTilt - glassTiltKicked
            if max(abs(d.x), abs(d.y)) > 0.026 { glassTiltKicked = glassTilt; idleKick() }
        }
    }
    private var glassTiltKicked: SIMD2<Float> = .zero

    /// 水面倒影：半折叠上半屏是封面类样式时，封面在池子顶边（折痕处）投一个轻微倒影。
    /// 和水底封面共用同一张图（同一路径只读一次盘、只建一张贴图）。
    /// - spec: 镜像几何（池子坐标，点）；nil / url == nil = 淡出
    public func setReflection(_ url: URL?, spec: PondReflection.Spec?) {
        if let spec { reflection.spec = spec }
        reflection.wantShown = spec != nil && url != nil
        if reflection.wantShown { idleKick() }
        guard let url, spec != nil else { return }
        let key = url.path
        if key == reflection.currentKey && !reflection.hasPendingSwap { return }
        loadCoverImage(url) { [weak self] img in self?.reflection.setImage(img, key: key) }
    }

    /// 水面倒影的动画状态（渲染器每帧推进）。
    public let reflection = PondReflection()

    /// 封面读图：同一路径只解一次（≤512px 正方形），水底封面和水面倒影共用。
    private func loadCoverImage(_ url: URL, then: @escaping (CGImage?) -> Void) {
        let key = url.path
        if let img = Self.coverCache.object(forKey: key as NSString) { then(img.image); return }
        coverWaiters[key, default: []].append(then)
        guard coverWaiters[key]?.count == 1 else { return }   // 已经在读了，等它
        Task.detached(priority: .userInitiated) {
            let img = PondCoverImage.load(url, maxPixel: 512)
            await MainActor.run {
                if let img { Self.coverCache.setObject(PondCoverImage.Box(img), forKey: key as NSString) }
                let waiters = self.coverWaiters.removeValue(forKey: key) ?? []
                waiters.forEach { $0(img) }
            }
        }
    }

    /// 手指在池子上轻点（没怎么移动就抬起）：池子视图坐标。水底封面点一下打开专辑卡用。
    public var onTap: ((CGPoint) -> Void)?

    /// 封面已经落定在池底（这时点它才有意义）
    public var coverSettled: Bool { cover.settled }

    private var coverWaiters: [String: [(CGImage?) -> Void]] = [:]
    private static let coverCache: NSCache<NSString, PondCoverImage.Box> = {
        let c = NSCache<NSString, PondCoverImage.Box>()
        c.countLimit = 8
        return c
    }()
    private func idleKick() { view?.wake() }

    /// 性能角标用：最近一秒实际画了几帧、当前目标帧率、每帧 GPU 耗时（毫秒）。
    public var stats: (fps: Int, target: Int, gpuMs: Double) { (statFPS, statTarget, statGPUms) }
    var statFPS = 0
    var statTarget = 60
    var statGPUms = 0.0

    /// 0…1，建议传低频能量（平滑后）。
    public var energy: Float {
        get { scene.energy }
        set { scene.energy = max(0, min(1, newValue)) * (1 - 0.8 * sleepLevel) }
    }

    // MARK: 音乐节拍（只动水面，不吓鱼）

    /// 音乐重拍打一圈柔和涟漪：只扰动水面高度场，**不走 `splash`/`touch`**（那条会吓鱼）。
    /// 位置 nil = 池心或空旷处（自动避开离鱼 1 个身长以内）；两次之间至少 0.25 秒，强度封顶。
    /// - Returns: 真的打出去了返回 true（被间隔/避让跳过返回 false）。
    @discardableResult
    public func pulse(at p: CGPoint? = nil, strength: Float, radius: Float? = nil) -> Bool {
        guard !suspended, !blackout else { return false }
        scene.cancelCalm()
        return scene.pulse(at: p, strength: strength * (1 - 0.6 * sleepLevel), radius: radius) != nil
    }

    /// 0…1 人声/中高频：焦散亮纹的亮度和流速。
    public var beatGlow: Float {
        get { scene.beatGlow }
        set { scene.beatGlow = max(0, min(1, newValue)) * (1 - 0.8 * sleepLevel) }
    }

    /// 鱼对节拍：不理会 / 轻微摆尾（都不会受惊逃开）。
    public var beatFish: PondScene.BeatFishResponse {
        get { scene.beatFish }
        set { scene.beatFish = newValue }
    }

    /// 每个鱼池帧（主线程、`scene.step` 之前）回调一次，参数是这一帧的 dt。给节拍驱动这类「跟着帧走」的外部逻辑用，
    /// 鱼池不画（后台 / 体检关鱼池 / 睡眠全黑）时不调。回调里别做重活。
    public var onFrame: ((Double) -> Void)?

    /// 音乐停了：1–2 秒内把节拍涟漪逐渐收平。
    public func calmWaves(seconds: Float = 1.5) { scene.calm(seconds: seconds) }

    /// 体检用：累计打出的节拍涟漪数、此刻有没有鱼在受惊逃窜。
    public var beatStats: (pulses: Int, fleeing: Int) {
        (scene.pulseCount, scene.school.filter { $0.state == .flee }.count)
    }
}

/// 鱼池视图：放进任意 SwiftUI 布局即可。
public struct PondView: UIViewRepresentable {
    let controller: PondController
    var preferredFPS: Int

    public init(controller: PondController, preferredFPS: Int = 60) {
        self.controller = controller
        self.preferredFPS = preferredFPS
    }

    public func makeUIView(context: Context) -> PondMTKView {
        let v = PondMTKView(controller: controller)
        return v
    }

    public func updateUIView(_ v: PondMTKView, context: Context) {}
}

public final class PondMTKView: MTKView, MTKViewDelegate {
    private let controller: PondController
    private let renderer: PondRenderer?
    private var last: CFTimeInterval = 0

    init(controller: PondController) {
        self.controller = controller
        let r = PondRenderer(colorFormat: .bgra8Unorm)
        r?.coverAnimator = controller.cover
        r?.reflection = controller.reflection
        renderer = r
        super.init(frame: .zero, device: r?.device)
        controller.view = self
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isOpaque = true
        backgroundColor = .black
        delegate = self
        isMultipleTouchEnabled = true
        // 3x 屏按 2x 渲染：像素量降到 44%，水面本身是柔的，肉眼几乎看不出差别
        contentScaleFactor = min(UIScreen.main.scale, 2)
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged),
                                               name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        powerChanged()
    }

    required init(coder: NSCoder) { fatalError() }

    private var maxFPS = 60
    private var idleSince: CFTimeInterval = 0
    /// 有新动画要开始（封面沉下）：立刻回到满帧
    func wake() { idleSince = CACurrentMediaTime() }

    @objc private func powerChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.maxFPS = Self.fpsCap(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                      thermal: ProcessInfo.processInfo.thermalState)
        }
    }

    /// 帧率上限：低电量 30；手机发热（serious）30，过热（critical）20。温度降回去自动恢复 60。
    static func fpsCap(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Int {
        var cap = lowPower ? 30 : 60
        switch thermal {
        case .serious: cap = min(cap, 30)
        case .critical: cap = min(cap, 20)
        default: break
        }
        return cap
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = renderScale
    }

    /// 正常 ≤2x；睡眠 1x（像素再降一半多，暗画面看不出差别）。
    private var renderScale: CGFloat {
        controller.sleepTarget > 0 ? 1 : min(window?.screen.scale ?? UIScreen.main.scale, 2)
    }

    /// 睡眠开关变了：帧率、分辨率、全黑暂停一起切。
    func applySleepPower() {
        let scale = renderScale
        if contentScaleFactor != scale { contentScaleFactor = scale }
        let off = controller.blackout
        if isPaused != off {
            isPaused = off          // 停掉显示链路，GPU 一帧都不画
            isHidden = off          // 不参与合成，露出底下的黑
            last = 0
            if off { controller.statFPS = 0; controller.statGPUms = 0 }
        }
        if controller.sleepTarget > 0 {
            preferredFramesPerSecond = min(controller.sleepFPS, maxFPS)
            controller.statTarget = preferredFramesPerSecond
        }
    }

    /// 有字或水花时 60 帧；没有后 1 秒降到 30 帧（鱼慢游、音乐涟漪 30 帧足够）。
    /// 睡眠时锁 sleepFPS（15），不受「有字 60 帧」影响。
    private func adaptFrameRate(now: CFTimeInterval) {
        if controller.isBusy { idleSince = now }
        let want = controller.sleepTarget > 0 ? min(controller.sleepFPS, maxFPS)
            : now - idleSince > 1 ? min(30, maxFPS) : maxFPS
        if preferredFramesPerSecond != want { preferredFramesPerSecond = want }
        controller.statTarget = want
    }

    private var frameCount = 0
    private var frameWindow: CFTimeInterval = 0
    private var gpuSum = 0.0
    private var gpuN = 0

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        controller.scene.resize(to: bounds.size)
    }

    public func draw(in view: MTKView) {
        guard !controller.suspended else { last = 0; return }
        guard let renderer, let drawable = currentDrawable, bounds.width > 1 else { return }
        let now = CACurrentMediaTime()
        let rawDt = last == 0 ? 1.0 / 60 : now - last
        last = now
        let scene = controller.scene
        adaptFrameRate(now: now)
        controller.stepSleep(dt: rawDt)
        // 睡眠：鱼游、字沉、涟漪传播都慢下来（最慢到 55%）
        let dt = rawDt * Double(1 - 0.45 * controller.sleepLevel)
        scene.resize(to: bounds.size)
        controller.onFrame?(dt)
        scene.step(dt: dt)
        guard let cb = renderer.makeCommandBuffer() else { return }
        renderer.surfaceGlare = controller.surfaceGlare
        renderer.coverRipple = controller.coverRipple
        renderer.coverGlass = controller.coverGlass
        renderer.coverSolid = controller.coverSolid
        renderer.glassTilt = controller.glassTilt
        renderer.fishSheen = controller.fishSheen
        renderer.encode(scene: scene, target: drawable.texture, size: bounds.size, dt: dt, commandBuffer: cb)
        cb.present(drawable)
        cb.addCompletedHandler { [weak self] b in
            let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
            DispatchQueue.main.async { self?.gpuSum += ms; self?.gpuN += 1 }
        }
        cb.commit()
        frameCount += 1
        if frameWindow == 0 { frameWindow = now }
        if now - frameWindow >= 1 {
            controller.statFPS = Int((Double(frameCount) / (now - frameWindow)).rounded())
            controller.statGPUms = gpuN > 0 ? gpuSum / Double(gpuN) : 0
            frameCount = 0; frameWindow = now; gpuSum = 0; gpuN = 0
        }
    }

    /// 轻点识别：按下的位置和时刻（只认单指）
    private var tapStart: (CGPoint, CFTimeInterval)?

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        idleSince = CACurrentMediaTime()
        for t in touches { controller.scene.touch(at: t.location(in: self), strength: 0.8) }
        tapStart = (event?.allTouches?.count ?? touches.count) == 1 ? touches.first.map { ($0.location(in: self), CACurrentMediaTime()) } : nil
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { controller.scene.drag(at: t.location(in: self)) }
        if let (p0, _) = tapStart, let p = touches.first?.location(in: self), hypot(p.x - p0.x, p.y - p0.y) > 12 { tapStart = nil }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { tapStart = nil }
        guard let (p0, t0) = tapStart, CACurrentMediaTime() - t0 < 0.4 else { return }
        controller.onTap?(p0)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { tapStart = nil }
}
#endif
