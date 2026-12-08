import CoreMotion
import PondKit
import UIKit

/// 玻璃方块封面跟手机倾斜：陀螺仪（deviceMotion 30Hz）→ 重力相对「零点」的角度 → 低通 → tanh 软限位 ±12°
/// → `PondController.glassTilt`。只转这块玻璃，鱼池、鱼、水都不动。
///
/// - 零点慢慢漂回当前姿势（约 3 秒）：手机一直斜着拿，玻璃会慢慢摆正，只有「晃一下」才看得出倾斜。
/// - 玻璃按「世界里放平」算：手机右边往下压，玻璃相对屏幕就是右边往上翘（像往水里看一块放平的玻璃）。
/// - 轴向按当前界面方向换算（Duo 折叠/展开、横竖屏界面方向会变，设备坐标系不变）。
/// - 半折叠封面流也用它晃专辑（`FoldFlowTilt`，缩到 ±8°），和玻璃共用「封面随手机晃动」开关。
/// - 停：封面不显示 / 样式不是玻璃 / 设置关掉 / 不在前台（进后台、锁屏、下拉控制中心）/ 减弱动态效果 / 低电量模式。
///   停了陀螺仪也关掉（不耗电），玻璃回零。
/// - `YD_GLASS_TILT=roll,pitch`（度）：模拟器 / 调试注入固定角度，不开陀螺仪。
@MainActor
final class GlassTiltMotion {
    static let shared = GlassTiltMotion()

    /// 设置键：封面样式 glass / tile（默认玻璃）
    static let glassTiltStyleKey = "pondCoverStyle"
    /// 设置键：封面随手机晃动（默认开；玻璃方块和半折叠封面流共用）
    static let glassTiltFollowKey = "glassTiltFollow"
    /// 设置键：鱼体质感（默认开）
    static let glassTiltSheenKey = "pondFishSheen"

    /// 软限位（弧度）：±12°
    static let glassTiltLimit: Float = 12 * .pi / 180
    /// 零点漂回的时间常数（秒）
    static let glassTiltZeroTau: Double = 3.0
    /// 低通时间常数（秒）：30Hz 采样下约 0.3 的系数，去掉手抖的毛刺
    static let glassTiltSmoothTau: Double = 0.09

    private let glassTiltManager = CMMotionManager()
    private weak var glassTiltController: PondController?

    // 外部条件（CoverSinkDriver 推进来）
    private var glassTiltCoverShown = false
    private var glassTiltIsGlass = true
    private var glassTiltFollow = true
    private var glassTiltSceneActive = true
    /// 半折叠上半屏的封面流在显示（FoldFlowMode 推进来）
    private var glassTiltFlowShown = false

    // 滤波状态（界面坐标，弧度）
    private var glassTiltZero: SIMD2<Double>?
    private var glassTiltSmooth: SIMD2<Double> = .zero
    private var glassTiltLastStamp: TimeInterval = 0
    private var glassTiltObservers: [NSObjectProtocol] = []

    /// 调试注入的固定角度（弧度，roll / pitch）
    private let glassTiltFixed: SIMD2<Float>? = {
        guard let e = ProcessInfo.processInfo.environment["YD_GLASS_TILT"] else { return nil }
        let n = e.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 2 else { return nil }
        return SIMD2(n[0], n[1]) * .pi / 180
    }()

    private init() {
        let nc = NotificationCenter.default
        glassTiltObservers.append(nc.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.glassTiltRefresh() }
        })
        glassTiltObservers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.glassTiltRefresh() }
        })
    }

    func glassTiltAttach(_ controller: PondController) {
        guard glassTiltController !== controller else { return }
        glassTiltController = controller
        glassTiltRefresh()
    }

    func glassTiltSet(coverShown: Bool? = nil, isGlass: Bool? = nil, follow: Bool? = nil, sceneActive: Bool? = nil,
                      flowShown: Bool? = nil) {
        if let flowShown { glassTiltFlowShown = flowShown }
        if let coverShown { glassTiltCoverShown = coverShown }
        if let isGlass { glassTiltIsGlass = isGlass }
        if let follow { glassTiltFollow = follow }
        if let sceneActive { glassTiltSceneActive = sceneActive }
        glassTiltRefresh()
    }

    /// 现在该不该跟着倾斜
    private var glassTiltGlassOn: Bool { glassTiltCoverShown && glassTiltIsGlass }

    private var glassTiltWanted: Bool {
        (glassTiltGlassOn || glassTiltFlowShown) && glassTiltFollow && glassTiltSceneActive
            && !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func glassTiltRefresh() {
        guard let controller = glassTiltController else { return }
        if let fixed = glassTiltFixed {
            // 调试注入：封面是玻璃且在显示就给固定角度（不看减弱动态 / 低电量，方便模拟器出图）
            controller.glassTilt = glassTiltGlassOn && glassTiltFollow ? fixed : .zero
            FoldFlowTilt.shared.set(glassTiltFlowShown && glassTiltFollow ? fixed : .zero)
            return
        }
        if glassTiltWanted { glassTiltStart() } else { glassTiltStop() }
    }

    private func glassTiltStart() {
        guard glassTiltManager.isDeviceMotionAvailable, !glassTiltManager.isDeviceMotionActive else { return }
        glassTiltZero = nil
        glassTiltSmooth = .zero
        glassTiltLastStamp = 0
        glassTiltManager.deviceMotionUpdateInterval = 1.0 / 30
        glassTiltManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            MainActor.assumeIsolated { self?.glassTiltSample(motion) }
        }
    }

    private func glassTiltStop() {
        if glassTiltManager.isDeviceMotionActive { glassTiltManager.stopDeviceMotionUpdates() }
        glassTiltZero = nil
        glassTiltSmooth = .zero
        glassTiltController?.glassTilt = .zero
        FoldFlowTilt.shared.set(.zero)
    }

    private func glassTiltSample(_ m: CMDeviceMotion) {
        guard let controller = glassTiltController, glassTiltWanted else { glassTiltStop(); return }
        let g = m.gravity     // 设备坐标：x 右、y 上（竖屏）、z 出屏幕；平放屏幕朝上 = (0, 0, -1)
        // 设备坐标 → 界面坐标（x = 界面右，y = 界面上）
        let (ix, iy): (Double, Double)
        switch Self.glassTiltInterfaceOrientation {
        case .landscapeLeft: (ix, iy) = (g.y, -g.x)
        case .landscapeRight: (ix, iy) = (-g.y, g.x)
        case .portraitUpsideDown: (ix, iy) = (-g.x, -g.y)
        default: (ix, iy) = (g.x, g.y)
        }
        // 重力在界面 x / y 上的分量 → 角度：右边往下压 ix > 0；下沿往下压 iy < 0
        let raw = SIMD2(asin(max(-1, min(1, ix))), asin(max(-1, min(1, iy))))
        let dt = glassTiltLastStamp == 0 ? 1.0 / 30 : max(0.001, min(0.2, m.timestamp - glassTiltLastStamp))
        glassTiltLastStamp = m.timestamp
        var zero = glassTiltZero ?? raw
        zero += (raw - zero) * min(1, dt / Self.glassTiltZeroTau)
        glassTiltZero = zero
        let rel = raw - zero
        glassTiltSmooth += (rel - glassTiltSmooth) * min(1, dt / (Self.glassTiltSmoothTau + dt))
        // 世界里放平的玻璃：手机右边往下 → 玻璃相对屏幕右边往上（roll 取反）；手机下沿往下 → 玻璃下沿往上
        let roll = -glassTiltSmooth.x
        let pitch = glassTiltSmooth.y
        let lim = Double(Self.glassTiltLimit)
        let tilt = SIMD2(Float(tanh(roll / lim) * lim), Float(tanh(pitch / lim) * lim))
        controller.glassTilt = glassTiltGlassOn ? tilt : .zero
        // 封面流：卡片立在上半屏，按「手机右边往下压 → 卡片右边往后倒」直接用重力方向（不取反）
        FoldFlowTilt.shared.set(glassTiltFlowShown ? SIMD2(-tilt.x, tilt.y) : .zero)
    }

    private static var glassTiltInterfaceOrientation: UIInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.effectiveGeometry.interfaceOrientation ?? .portrait
    }
}
