import SwiftUI

/// 滚轮孔的几何：底栏胶囊往内收一圈的「小一号胶囊」通孔——上、下、右三面离胶囊外沿
/// 同样厚的玻璃（胶囊高的 14.5%），右端圆弧跟胶囊右端同心，左端同样整圆。
/// 滚筒悬在孔中间，左右两根细销钉从滚筒端面伸出、直接插进孔壁玻璃里。
/// 玻璃抠孔（MusicDock）与 Canvas 绘制共用这里，保证孔边严丝合缝。
enum RollerHole {
    /// 画布往左右各多伸出这么宽，用来画埋进孔壁玻璃里的那段销钉。
    static let bleed: CGFloat = 9

    /// 孔边到胶囊外沿的玻璃厚度。
    static func rim(rowHeight: CGFloat) -> CGFloat { (rowHeight * 0.145).rounded() }

    /// 滚轮控件 frame（离胶囊外沿 pad）到孔边还要再收多少。
    static func inset(rowHeight: CGFloat, controlHeight: CGFloat) -> CGFloat {
        max(0, rim(rowHeight: rowHeight) - (rowHeight - controlHeight) / 2)
    }

    static func hole(control: CGRect, inset: CGFloat) -> CGRect {
        control.insetBy(dx: min(inset, control.width / 4), dy: min(inset, control.height / 4))
    }

    /// 孔 = 整圆两端的连续曲率胶囊，跟底栏 DockShape 同一种圆角。
    static func path(_ hole: CGRect) -> Path {
        Path(roundedRect: hole, cornerRadius: min(hole.height, hole.width) / 2, style: .continuous)
    }

    /// 滚筒比孔小一圈：高 = 孔高 82%，左右各让出孔高 35% 露销钉（比上一版宽高都缩约 17%）。
    static func drum(in hole: CGRect) -> CGRect {
        let h = (hole.height * 0.82).rounded()
        let w = max(h * 0.8, (hole.width - hole.height * 0.7).rounded())
        return CGRect(x: hole.midX - w / 2, y: hole.midY - h / 2, width: w, height: h)
    }

    /// 底栏玻璃（高 dock 的那块）上抠的孔：孔固定在最底一行（NowCapsule，高 rowHeight）右侧。
    /// RollerHoleDockShape 抠玻璃、单测都走这里。
    static func dockHole(in dock: CGRect, rowHeight: CGFloat, pad: CGFloat, rollerWidth: CGFloat) -> CGRect {
        let control = CGRect(x: dock.maxX - pad - rollerWidth, y: dock.maxY - rowHeight + pad,
                             width: rollerWidth, height: rowHeight - pad * 2)
        return hole(control: control, inset: inset(rowHeight: rowHeight, controlHeight: control.height))
    }

    /// 销钉中心在曲目行里的 y（滚轮控件高 rowHeight − 2·pad、在行里竖直居中；与 MechanicalRoller.layout 同算法）。
    /// 进度条中心 DockTrackLayout.scrubberCenterY 必须等于它。
    static func pinCenterY(rowHeight: CGFloat, pad: CGFloat) -> CGFloat {
        let controlHeight = rowHeight - pad * 2
        let control = CGRect(x: 0, y: pad, width: controlHeight * 2.7, height: controlHeight)
        return drum(in: hole(control: control, inset: inset(rowHeight: rowHeight, controlHeight: controlHeight))).midY
    }

    /// 滚筒圆角加大，四角跟孔的整圆端头大致同心。
    static func drumRadius(_ drum: CGRect) -> CGFloat {
        min(drum.height * 0.42, drum.width * 0.25)
    }
}

private extension View {
    /// 玻璃滚筒本体：系统透明款液态玻璃（比常规款通透，能隐约看见后面的鱼池并带圆柱折射）。
    @ViewBuilder
    func rollerClearGlass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.clear, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// 滚轮配色令牌：钛灰金属 + 玻璃切面的绿灰折射色。滚轮所有颜色只从这里取。
private enum RollerPalette {
    /// 暖中性钛灰（金属本色，不随玻璃染色）。
    static func titanium(_ value: Double) -> Color {
        .init(red: value, green: value * 0.98, blue: value * 0.94)
    }
    /// 厚玻璃被切穿后切面透出的绿灰色。
    static let glassSlice = Color(red: 0.66, green: 0.78, blue: 0.71)
    static let glassSliceDeep = Color(red: 0.16, green: 0.23, blue: 0.20)
    /// 玻璃滚筒底部焦散的冷白亮线。
    static let caustic = Color(red: 0.86, green: 1.0, blue: 0.95)
    static let light = Color.white
    static let shade = Color.black
}

/// 悬在底栏玻璃通孔里的滚筒，两根细销钉从滚筒端面伸出、直接插进孔壁玻璃。
/// 孔本身由 MusicDock 在玻璃形状上抠掉（孔里直接透出鱼池），这里只画
/// 投影、孔壁切面、销钉（含埋进玻璃那段）、滚筒本体和随转动的刻字。
struct MechanicalRoller: View, Animatable {
    var angle: CGFloat
    let playing: Bool
    let depressed: Bool
    /// 控件 frame 到孔边的内缩（RollerHole.inset）。
    var holeInset: CGFloat = 0
    var animatableData: CGFloat {
        get { angle }
        set { angle = newValue }
    }

    private struct Layout {
        let hole: CGRect
        let drum: CGRect
        let radius: CGFloat
        let pinD: CGFloat
    }

    private func layout(_ size: CGSize) -> Layout? {
        guard size.width > 12 + RollerHole.bleed * 2, size.height > 12 else { return nil }
        let control = CGRect(x: RollerHole.bleed, y: 0, width: size.width - RollerHole.bleed * 2, height: size.height)
        let hole = RollerHole.hole(control: control, inset: holeInset)
        let drum = RollerHole.drum(in: hole).offsetBy(dx: 0, dy: depressed ? 1 : 0)
        return Layout(hole: hole, drum: drum, radius: RollerHole.drumRadius(drum),
                      pinD: max(2.6, min(4, drum.height * 0.075)))
    }

    var body: some View {
        GeometryReader { geo in
            if let l = layout(geo.size) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        let holePath = RollerHole.path(l.hole)
                        buriedPins(l, holePath: holePath, canvas: CGRect(origin: .zero, size: geo.size), on: context)
                        var c = context
                        c.clip(to: holePath)
                        castShadow(l, on: c)
                        cutFaces(holePath, hole: l.hole, on: c)
                        for side: CGFloat in [-1, 1] { drawPin(side: side, l, on: c) }
                    }
                    // 滚轮只剩玻璃一种材质（钛灰已删；旧存档 rollerMaterial=titanium 不再读取，一律画玻璃）。
                    Color.clear
                        .frame(width: l.drum.width, height: l.drum.height)
                        .rollerClearGlass(RoundedRectangle(cornerRadius: l.radius))
                        .offset(x: l.drum.minX, y: l.drum.minY)
                    Canvas { context, _ in drawGlassRoller(l.drum, on: context) }
                }
            }
        }
        .padding(.horizontal, -RollerHole.bleed)
        .accessibilityHidden(true)
    }

    // MARK: 投影：滚筒和销钉落在孔后背景上的柔和阴影；按下时阴影收紧。玻璃滚筒阴影更淡。

    private func castShadow(_ l: Layout, on context: GraphicsContext) {
        let drop: CGFloat = depressed ? 1.6 : 3
        var s = context
        s.addFilter(.blur(radius: depressed ? 1.3 : 2.2))
        let body = l.drum.insetBy(dx: depressed ? 2 : 1, dy: depressed ? 0.8 : 0).offsetBy(dx: 0, dy: drop)
        s.fill(Path(roundedRect: body, cornerRadius: l.radius),
               with: .color(RollerPalette.shade.opacity((depressed ? 0.82 : 0.7) * 0.5)))
        let axle = CGRect(x: l.hole.minX, y: l.drum.midY - l.pinD / 2 + drop + 1, width: l.hole.width, height: l.pinD)
        s.fill(Path(roundedRect: axle, cornerRadius: l.pinD / 2), with: .color(RollerPalette.shade.opacity(0.5)))
    }

    // MARK: 孔壁切面：上沿亮、下沿暗，切面带一点玻璃折射的绿灰。

    private func cutFaces(_ holePath: Path, hole: CGRect, on c: GraphicsContext) {
        let top = holePath.subtracting(holePath.offsetBy(dx: 0, dy: 2.4))
        let bottom = holePath.subtracting(holePath.offsetBy(dx: 0, dy: -1.8))
        let left = holePath.subtracting(holePath.offsetBy(dx: 1.6, dy: 0))
        let right = holePath.subtracting(holePath.offsetBy(dx: -1.6, dy: 0))
        let sideTint = Gradient(stops: [
            .init(color: RollerPalette.glassSlice.opacity(0.55), location: 0),
            .init(color: RollerPalette.glassSlice.opacity(0.22), location: 0.5),
            .init(color: RollerPalette.glassSliceDeep.opacity(0.45), location: 1)
        ])
        let vertical = (start: CGPoint(x: hole.midX, y: hole.minY), end: CGPoint(x: hole.midX, y: hole.maxY))
        c.fill(left, with: .linearGradient(sideTint, startPoint: vertical.start, endPoint: vertical.end))
        c.fill(right, with: .linearGradient(sideTint, startPoint: vertical.start, endPoint: vertical.end))
        // 上沿内壁迎光：绿灰切面 + 最外一条亮线。
        c.fill(top, with: .color(RollerPalette.glassSlice.opacity(0.62)))
        c.stroke(holePath.offsetBy(dx: 0, dy: 0.3), with: .linearGradient(
            Gradient(stops: [.init(color: RollerPalette.light.opacity(0.9), location: 0),
                             .init(color: RollerPalette.light.opacity(0.25), location: 0.22),
                             .init(color: .clear, location: 0.4)]),
            startPoint: vertical.start, endPoint: vertical.end), lineWidth: 1.4)
        // 下沿内壁背光：深绿灰暗边。
        c.fill(bottom, with: .color(RollerPalette.glassSliceDeep.opacity(0.78)))
        c.stroke(holePath, with: .linearGradient(
            Gradient(stops: [.init(color: .clear, location: 0.6),
                             .init(color: RollerPalette.shade.opacity(0.55), location: 1)]),
            startPoint: vertical.start, endPoint: vertical.end), lineWidth: 1.6)
    }

    // MARK: 销钉：不随滚筒转；从滚筒端面中心伸出，一直插进孔壁玻璃，没有钉帽。

    private var pinGradient: Gradient {
        Gradient(stops: [
            .init(color: RollerPalette.titanium(0.18), location: 0),
            .init(color: RollerPalette.titanium(0.78), location: 0.32),
            .init(color: RollerPalette.titanium(0.50), location: 0.58),
            .init(color: RollerPalette.titanium(0.15), location: 1)
        ])
    }

    /// 孔里露在外面的那段：孔壁 → 滚筒端面里一点（玻璃滚筒能隐约透出插进去的销钉）。
    private func drawPin(side: CGFloat, _ l: Layout, on c: GraphicsContext) {
        let d = l.pinD, y = l.drum.midY
        let wallX = side < 0 ? l.hole.minX : l.hole.maxX
        let reach: CGFloat = 7
        let tipX = side < 0 ? l.drum.minX + reach : l.drum.maxX - reach
        let pin = CGRect(x: min(wallX, tipX), y: y - d / 2, width: abs(tipX - wallX), height: d)
        c.fill(Path(roundedRect: pin, cornerRadius: d / 2), with: .linearGradient(
            pinGradient, startPoint: CGPoint(x: pin.midX, y: pin.minY), endPoint: CGPoint(x: pin.midX, y: pin.maxY)))
        // 圆柱高光
        c.fill(Path(CGRect(x: pin.minX, y: pin.minY + d * 0.26, width: pin.width, height: max(0.5, d * 0.16))),
               with: .color(RollerPalette.light.opacity(0.7)))
        // 孔壁切面上销钉插入处的接触暗影
        var s = c
        s.addFilter(.blur(radius: 1.1))
        s.fill(Path(ellipseIn: CGRect(x: wallX - 1.6, y: y - d * 1.2, width: 3.2, height: d * 2.4)),
               with: .color(RollerPalette.shade.opacity(0.55)))
    }

    /// 埋进孔壁玻璃那段：被玻璃盖着，变淡、略放大、往下折射偏一点、带绿灰，越深越隐。
    private func buriedPins(_ l: Layout, holePath: Path, canvas: CGRect, on context: GraphicsContext) {
        let d = l.pinD * 1.12, y = l.drum.midY + 0.7
        let depth = min(RollerHole.bleed - 1.5, holeInset + RollerHole.bleed - 2)
        guard depth > 1 else { return }
        var c = context
        c.clip(to: Path(canvas).subtracting(holePath))
        for side: CGFloat in [-1, 1] {
            let wallX = side < 0 ? l.hole.minX : l.hole.maxX
            let seg = CGRect(x: side < 0 ? wallX - depth : wallX - 0.5, y: y - d / 2, width: depth + 0.5, height: d)
            c.drawLayer { layer in
                layer.fill(Path(roundedRect: seg, cornerRadius: d / 2), with: .linearGradient(
                    Gradient(stops: [
                        .init(color: RollerPalette.glassSliceDeep.opacity(0.55), location: 0),
                        .init(color: RollerPalette.glassSlice.opacity(0.75), location: 0.34),
                        .init(color: RollerPalette.titanium(0.52).opacity(0.6), location: 0.6),
                        .init(color: RollerPalette.glassSliceDeep.opacity(0.5), location: 1)
                    ]),
                    startPoint: CGPoint(x: seg.midX, y: seg.minY), endPoint: CGPoint(x: seg.midX, y: seg.maxY)))
                layer.fill(Path(CGRect(x: seg.minX, y: seg.minY + d * 0.28, width: seg.width, height: 0.5)),
                           with: .color(RollerPalette.light.opacity(0.45)))
                // 越往玻璃深处越淡
                layer.blendMode = .destinationIn
                let inner = CGPoint(x: wallX, y: y), outer = CGPoint(x: wallX - side * depth, y: y)
                layer.fill(Path(seg.insetBy(dx: -1, dy: -1)), with: .linearGradient(
                    Gradient(colors: [.black.opacity(0.85), .black.opacity(0.08)]), startPoint: inner, endPoint: outer))
            }
        }
    }

    // MARK: 玻璃滚筒：系统液态玻璃做本体（透出鱼池），这里只叠圆柱光影、刻槽和磨砂刻字。

    private func drawGlassRoller(_ face: CGRect, on context: GraphicsContext) {
        let r = RollerHole.drumRadius(face)
        let outline = Path(roundedRect: face, cornerRadius: r)
        var c = context
        c.clip(to: outline)
        let vertical = (start: CGPoint(x: face.midX, y: face.minY), end: CGPoint(x: face.midX, y: face.maxY))
        // 圆柱体积：上沿迎光、中段通透、下沿厚玻璃发暗。
        c.fill(outline, with: .linearGradient(Gradient(stops: [
            .init(color: RollerPalette.light.opacity(0.30), location: 0),
            .init(color: RollerPalette.light.opacity(0.06), location: 0.22),
            .init(color: .clear, location: 0.45),
            .init(color: RollerPalette.glassSliceDeep.opacity(0.18), location: 0.72),
            .init(color: RollerPalette.glassSliceDeep.opacity(0.62), location: 1)
        ]), startPoint: vertical.start, endPoint: vertical.end))

        // 圆柱折射的横向拉伸：随转动滚过的细横纹。
        for i in -30...30 {
            guard let row = CapsulePaging.rollerProjection(CGFloat(i) * 0.105 + angle) else { continue }
            let y = face.midY + row.offset * face.height / 2
            let variation = CGFloat((i + 30) * 37 % 17) / 17
            c.fill(Path(CGRect(x: face.minX, y: y, width: face.width, height: 0.4 * row.facing)),
                   with: .color(RollerPalette.light.opacity((0.03 + 0.07 * variation) * row.facing)))
        }

        // 两端厚玻璃边：略暗 + 一圈亮边。
        c.fill(outline, with: .linearGradient(Gradient(stops: [
            .init(color: RollerPalette.glassSliceDeep.opacity(0.42), location: 0), .init(color: .clear, location: 0.12),
            .init(color: .clear, location: 0.88), .init(color: RollerPalette.glassSliceDeep.opacity(0.42), location: 1)
        ]), startPoint: .init(x: face.minX, y: face.midY), endPoint: .init(x: face.maxX, y: face.midY)))

        glassGrooves(in: face, on: c)
        let markWidth = min(16, face.width * 0.31)
        frost(playing ? .pause : .play, in: face, width: markWidth, theta: angle, on: c)
        frost(.up, in: face, width: markWidth * 0.62, theta: angle - 0.72, on: c)
        frost(.down, in: face, width: markWidth * 0.62, theta: angle + 0.72, on: c)

        // 上沿一条亮高光，下沿焦散亮线 + 暗边。
        let hx = face.width * 0.08
        c.fill(Path(roundedRect: CGRect(x: face.minX + hx, y: face.minY + face.height * 0.1,
                                        width: face.width - hx * 2, height: 1.3), cornerRadius: 0.65),
               with: .linearGradient(Gradient(stops: [
                   .init(color: .clear, location: 0), .init(color: RollerPalette.light.opacity(0.9), location: 0.2),
                   .init(color: RollerPalette.light.opacity(0.9), location: 0.8), .init(color: .clear, location: 1)
               ]), startPoint: .init(x: face.minX + hx, y: 0), endPoint: .init(x: face.maxX - hx, y: 0)))
        c.fill(Path(roundedRect: CGRect(x: face.minX + hx * 1.4, y: face.maxY - face.height * 0.17,
                                        width: face.width - hx * 2.8, height: 0.9), cornerRadius: 0.45),
               with: .linearGradient(Gradient(stops: [
                   .init(color: .clear, location: 0), .init(color: RollerPalette.caustic.opacity(0.6), location: 0.3),
                   .init(color: RollerPalette.caustic.opacity(0.6), location: 0.7), .init(color: .clear, location: 1)
               ]), startPoint: .init(x: face.minX + hx, y: 0), endPoint: .init(x: face.maxX - hx, y: 0)))
        c.stroke(outline, with: .linearGradient(Gradient(stops: [
            .init(color: RollerPalette.light.opacity(0.55), location: 0),
            .init(color: RollerPalette.light.opacity(0.12), location: 0.4),
            .init(color: RollerPalette.shade.opacity(0.5), location: 1)
        ]), startPoint: vertical.start, endPoint: vertical.end), lineWidth: 1.2)
        if depressed { c.fill(outline, with: .color(RollerPalette.shade.opacity(0.08))) }
    }

    /// 玻璃里刻出的细槽：亮边 + 暗边。
    private func glassGrooves(in r: CGRect, on c: GraphicsContext) {
        let count = max(4, min(11, Int(r.width * 0.08)))
        for side: CGFloat in [-1, 1] {
            for i in 0..<count {
                let position = 0.245 + CGFloat(i) / CGFloat(count - 1) * 0.15
                let x = r.midX + side * r.width * position
                let edge = x - side * min(r.width * 0.021, 2.8)
                let groove = Path { p in
                    p.move(to: CGPoint(x: edge, y: r.minY))
                    p.addQuadCurve(to: CGPoint(x: edge, y: r.maxY), control: CGPoint(x: x + (x - edge), y: r.midY))
                }
                c.stroke(groove.applying(.init(translationX: 0.6, y: 0)), with: .color(RollerPalette.light.opacity(0.42)), lineWidth: 0.55)
                c.stroke(groove, with: .color(RollerPalette.glassSliceDeep.opacity(0.42)), lineWidth: 0.6)
            }
        }
    }

    /// 玻璃里的磨砂刻字：半透明白 + 下沿一线暗影 + 上沿亮边。
    private func frost(_ mark: Mark, in r: CGRect, width: CGFloat, theta: CGFloat, on c: GraphicsContext) {
        guard let row = CapsulePaging.rollerProjection(theta) else { return }
        let shape = markPath(mark, in: r, width: width, row: row)
        let shadow = shape.applying(.init(translationX: 0, y: 0.6 * row.facing))
        if mark == .up || mark == .down {
            let cut = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            c.stroke(shadow, with: .color(RollerPalette.glassSliceDeep.opacity(0.4 * row.facing)), style: cut)
            c.stroke(shape, with: .color(RollerPalette.light.opacity(0.55 * row.facing)), style: cut)
        } else {
            c.fill(shadow, with: .color(RollerPalette.glassSliceDeep.opacity(0.45 * row.facing)))
            c.fill(shape, with: .color(RollerPalette.light.opacity(0.5 * row.facing)))
            c.stroke(shape, with: .color(RollerPalette.light.opacity(0.7 * row.facing)), lineWidth: 0.5)
        }
    }

    private enum Mark { case play, pause, up, down }

    private func markPath(_ mark: Mark, in r: CGRect, width: CGFloat, row: (offset: CGFloat, facing: CGFloat)) -> Path {
        let x = r.midX, y = r.midY + r.height / 2 * row.offset
        let half = width / 2, tall = half * row.facing
        return Path { p in
            switch mark {
            case .pause:
                for offset: CGFloat in [-0.74, 0.25] {
                    p.addRoundedRect(in: CGRect(x: x + half * offset, y: y - tall, width: half * 0.49, height: tall * 2),
                                     cornerSize: CGSize(width: 0.55, height: min(0.55, tall)))
                }
            case .play:
                p.addLines([.init(x: x - half * 0.64, y: y - tall), .init(x: x + half * 0.86, y: y),
                            .init(x: x - half * 0.64, y: y + tall)])
                p.closeSubpath()
            case .up, .down:
                let tip = (mark == .up ? -1 : 1) * tall * 0.57
                p.addLines([.init(x: x - half, y: y - tip), .init(x: x, y: y + tip), .init(x: x + half, y: y - tip)])
            }
        }
    }
}

/// 底栏玻璃外形，右下角按滚轮位置抠掉一个「小一号胶囊」通孔，孔里直接透出鱼池。
/// 孔固定在底栏最底一行（NowCapsule）右侧，跟底栏高度变化无关。
struct RollerHoleDockShape: Shape {
    let radius: CGFloat
    /// NowCapsule 的行高与封面/滚轮到胶囊边的内边距。
    let rowHeight: CGFloat
    let pad: CGFloat
    let rollerWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let outer = DockShape(radius: radius).path(in: rect)
        let hole = RollerHole.dockHole(in: rect, rowHeight: rowHeight, pad: pad, rollerWidth: rollerWidth)
        guard hole.minY > rect.minY, hole.minX > rect.minX else { return outer }
        return outer.subtracting(RollerHole.path(hole))
    }
}
