import SwiftUI

/// 睡眠模式画面：盖在整个舞台上（鱼池本身已在着色器里压暗变暖，这里只画字和面板）。
/// - 完全展开：整屏暗池，顶上一行极淡的时钟 / 剩余时间。
/// - 半折叠：上半屏只留极暗封面 + 时钟 + 歌名一行；下半屏全黑（鱼池停画）。
/// - 轻点出暗色小面板（剩余时间、定时、亮度、退出）；双击或点「退出」才恢复。
struct SleepOverlay: View {
    @Bindable var sleep: SleepMode
    @ObservedObject var player: SongPlayer
    let layout: StageLayout
    let size: CGSize

    /// 暖灰：字和图标都用它，蓝通道很低。
    static let warm = Color(red: 0.78, green: 0.62, blue: 0.44)

    /// 字的亮度跟着睡眠亮度走（亮度 15% → 字约 36%），到点后跟画面一起落到 0。
    private var ink: Double { min(0.85, 0.18 + sleep.brightness * 1.2) * sleep.light }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 吃掉所有触摸：碰池子不溅水、不出声、不点亮
            Color.black.opacity(0.001)
            if layout.fold {
                foldPane
                    .frame(width: layout.lyrics.width, height: layout.lyrics.height)
                    .offset(x: layout.lyrics.minX, y: layout.lyrics.minY)
                Color.black
                    .frame(width: size.width, height: max(0, size.height - layout.lyrics.maxY))
                    .offset(y: layout.lyrics.maxY)
            } else if sleep.showClock {
                flatClock
                    .frame(width: size.width)
                    .padding(.top, 62)
            }
            if sleep.panelShown {
                let area = layout.fold ? layout.lyrics : CGRect(origin: .zero, size: size)
                SleepPanel(sleep: sleep)
                    .frame(maxWidth: min(area.width - 32, 440))
                    .position(x: area.midX, y: area.midY)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { withAnimation(.easeInOut(duration: 0.6)) { sleep.exit() } }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.35)) {
                if sleep.panelShown { sleep.panelShown = false } else { sleep.showPanel() }
            }
        }
        .onAppear { sleep.lowerBlack = layout.fold }
        .onChange(of: layout.fold) { _, f in sleep.lowerBlack = f }
        .onDisappear { sleep.lowerBlack = false }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "退出睡眠") { sleep.exit() }
    }

    // MARK: 完全展开：顶上一行

    private var flatClock: some View {
        TimelineView(.everyMinute) { tl in
            HStack(spacing: 8) {
                Image(systemName: "moon.fill").font(.system(size: 11))
                Text(tl.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .monospacedDigit()
                Text("·")
                Text(sleep.statusText)
            }
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Self.warm.opacity(ink))
            .frame(maxWidth: .infinity)
        }
        .allowsHitTesting(false)
    }

    // MARK: 半折叠：上半屏

    private var foldPane: some View {
        ZStack {
            Color.black
            // 封面极暗：只剩一点颜色，暖色压过
            if let u = player.cover, let img = UIImage(contentsOfFile: u.path) {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: layout.lyrics.width, height: layout.lyrics.height)
                    .blur(radius: 40)
                    .saturation(0.5)
                    .colorMultiply(Color(red: 1, green: 0.7, blue: 0.4))
                    .opacity(sleep.brightness * 0.45 * sleep.light)
                    .clipped()
            }
            VStack(spacing: 10) {
                if sleep.showClock {
                    TimelineView(.everyMinute) { tl in
                        Text(tl.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                            .font(.system(size: 64, weight: .ultraLight).monospacedDigit())
                    }
                }
                Text(player.title + (player.artist.isEmpty ? "" : "  ·  " + player.artist))
                    .font(.system(size: 15))
                    .lineLimit(1)
                    .padding(.horizontal, 40)
                if sleep.showClock {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.fill").font(.system(size: 10))
                        Text(sleep.statusText)
                    }
                    .font(.system(size: 12))
                    .opacity(0.8)
                }
            }
            .foregroundStyle(Self.warm.opacity(ink))
            .opacity(sleep.panelShown ? 0 : 1)
        }
        .allowsHitTesting(false)
    }
}

/// 轻点出来的暗色小面板：剩余时间、定时、调亮度、退出。不用玻璃（玻璃会透出亮光），用近黑底 + 暖灰字。
struct SleepPanel: View {
    @Bindable var sleep: SleepMode
    private let warm = SleepOverlay.warm

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "moon.fill")
                Text("睡眠模式").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(sleep.statusText).font(.system(size: 13)).opacity(0.75)
            }
            ViewThatFits(in: .horizontal) {
                chips
                ScrollView(.horizontal, showsIndicators: false) { chips }
            }
            HStack(spacing: 10) {
                Image(systemName: "sun.min").font(.system(size: 13))
                SleepDimSlider(value: Binding(get: { sleep.brightness },
                                              set: { sleep.brightness = $0; sleep.touchPanel() }),
                               range: SleepMode.brightnessRange, tint: warm)
                Image(systemName: "sun.max").font(.system(size: 13))
                Text("\(Int((sleep.brightness * 100).rounded()))%")
                    .font(.system(size: 12).monospacedDigit()).frame(width: 34, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Button { withAnimation(.easeInOut(duration: 0.3)) { sleep.panelShown = false } } label: {
                    Text("收起").frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(.white.opacity(0.05), in: Capsule())
                }
                Button { withAnimation(.easeInOut(duration: 0.6)) { sleep.exit() } } label: {
                    Text("退出睡眠").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(warm.opacity(0.2), in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 14))
            Text("双击屏幕也可退出").font(.system(size: 11)).opacity(0.5).frame(maxWidth: .infinity)
        }
        .foregroundStyle(warm.opacity(0.78))
        .padding(16)
        .background(Color(red: 0.05, green: 0.04, blue: 0.03), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(warm.opacity(0.12), lineWidth: 0.8))
        .contentShape(Rectangle())
        .onTapGesture { sleep.touchPanel() }   // 面板上点空白不关面板
    }

    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(SleepTimerChoice.allCases) { c in
                let on = c == sleep.choice
                Button { sleep.setChoice(c) } label: {
                    Text(c.short)
                        .font(.system(size: 13, weight: on ? .semibold : .regular))
                        .fixedSize()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? warm.opacity(0.22) : .white.opacity(0.05), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 暗色滑条：系统 Slider 的白色圆钮在黑屏里太亮，这里画一个暖灰小圆钮。
struct SleepDimSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let tint: Color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, knob: CGFloat = 18
            let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = knob / 2 + CGFloat(f) * (w - knob)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08)).frame(height: 4)
                Capsule().fill(tint.opacity(0.45)).frame(width: x, height: 4)
                Circle().fill(tint.opacity(0.55)).frame(width: knob, height: knob)
                    .offset(x: x - knob / 2)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let t = min(max((d.location.x - knob / 2) / (w - knob), 0), 1)
                value = range.lowerBound + Double(t) * (range.upperBound - range.lowerBound)
            })
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("睡眠亮度")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { dir in
            let step = 0.02
            value = min(max(value + (dir == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

/// 夜晚模式开始时间后、充电、放歌时的轻提示。一晚只弹一次，点「不要」或不理它都不再弹。
struct SleepAskToast: View {
    @Bindable var sleep: SleepMode

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.zzz.fill").foregroundStyle(SleepOverlay.warm)
            Text("夜深了，要进睡眠模式吗").font(.system(size: 14))
            Button("不要") { withAnimation { sleep.askShown = false } }
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
            Button("进入") { withAnimation(.easeInOut(duration: 0.6)) { sleep.enter() } }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(SleepOverlay.warm)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .liquidGlass(Capsule())
        .foregroundStyle(.white)
    }
}
