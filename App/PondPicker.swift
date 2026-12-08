import PondKit
import SwiftUI

/// 系统卡片版（自带导航栏）：给需要单独弹出的入口用。面板里「我的 → 外观」走 `PondPickerForm` 嵌入版。
struct PondPicker: View {
    let controller: PondController
    @Binding var lyricFont: String
    @Binding var lyricMode: LyricMode
    @Binding var backing: LyricBacking
    @Binding var lyricTemplate: String

    var body: some View {
        NavigationStack {
            PondPickerForm(controller: controller, lyricFont: $lyricFont, lyricMode: $lyricMode, backing: $backing,
                           lyricTemplate: $lyricTemplate)
                .navigationTitle("鱼池").navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// 鱼池与歌词样式表单主体（sheet 版和底栏面板内嵌版共用一份，水声 / 睡眠两节两边都有）。
/// `embedded`：嵌进液态玻璃面板时表单底透明，露出玻璃。
struct PondPickerForm: View {
    let controller: PondController
    @Binding var lyricFont: String
    @Binding var lyricMode: LyricMode
    @Binding var backing: LyricBacking
    @Binding var lyricTemplate: String
    var embedded = false
    /// 有播放器 = 第一节显示「待播清单」入口（面板内嵌版）。
    var player: SongPlayer? = nil
    @AppStorage("flowBgBlur") private var flowBgBlur: Double = 50
    @AppStorage("lyricInk") private var lyricInk = true
    @AppStorage("lyricHalo") private var lyricHalo = true
    @AppStorage("lyricTrans") private var lyricTrans = false
    @AppStorage("foldCover") private var foldCover: FoldCoverStyle = .whole
    @AppStorage(CoverSink.storageKey) private var coverUnderwater = true
    @AppStorage(CoverSink.alignKey) private var coverAlign = CoverResidentLayout.Align.left.rawValue
    @AppStorage(CoverSink.glareKey) private var surfaceGlare = CoverSink.defaultGlare
    @AppStorage(CoverSink.rippleKey) private var coverRipple = CoverSink.defaultRipple
    @AppStorage(GlassTiltMotion.glassTiltFollowKey) private var glassTiltFollow = true
    @AppStorage(GlassTiltMotion.glassTiltSheenKey) private var glassTiltSheen = true
    @AppStorage(PondSFX.enabledKey) private var sfxOn = true
    @AppStorage(PondSFX.impactKey) private var sfxImpact = false
    @AppStorage(PondSFX.touchKey) private var sfxTouch = true
    @AppStorage(PondSFX.volumeKey) private var sfxVolume = PondSFX.defaultVolume
    @AppStorage(SleepMode.timerKey) private var sleepTimer = SleepTimerChoice.m45.rawValue
    @AppStorage(SleepMode.brightnessKey) private var sleepBrightness = SleepMode.defaultBrightness
    @AppStorage(SleepMode.clockKey) private var sleepClock = true
    @AppStorage(SleepMode.startMinuteKey) private var sleepStartMinute = SleepClock.defaultStartMinute
    /// 面板设置 Tab 推进来的分类（只看这一类）；sheet 版 / 旧版「我的 → 外观」= nil，整张表单都显示。
    @ObservedObject private var nav = SettingsNav.shared
    private var shown: SettingsCategory? { embedded ? nav.category : nil }
    @State private var theme: String = ""
    @State private var fish: Set<String> = []

    /// 「夜晚模式开始时间」：DatePicker 只要时分，存成一天中的分钟数。
    private var sleepStartBinding: Binding<Date> {
        Binding(
            get: {
                let m = ((sleepStartMinute % 1440) + 1440) % 1440
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { sleepStartMinute = SleepClock.minuteOfDay($0) }
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    if let player {
                        PlayQueueEntryRow(player: player) {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) { SongMenuCenter.shared.queueOpen = true }
                        }
                    }
                    CrossfadeSettingRow()
                    WarmCacheSettingRows()
                } header: { Text("播放") } footer: {
                    Text((player != nil ? "长按底栏播放滚筒：下一首播放、加入歌单、新建歌单、去歌手页、去专辑页。\n" : "")
                         + CrossfadeSettingRow.footer
                         + "\n秒开缓存：放过 10 秒的歌留一份在本机（最多 30 首 / 800MB），打开 App 先随机放缓存里的一首，下一首接推荐；退出某家登录会一起删掉这家的。")
                }
                .settingsCategory(.play, shown: shown)
                Group {
                    Section("池底主题") {
                        Picker("主题", selection: $theme) {
                            ForEach(controller.catalog.themes) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    Section {
                        Toggle("水底封面", isOn: $coverUnderwater)
                        if coverUnderwater {
                            Picker("位置", selection: $coverAlign) {
                                Text("靠左").tag(CoverResidentLayout.Align.left.rawValue)
                                Text("居中").tag(CoverResidentLayout.Align.center.rawValue)
                            }
                            .pickerStyle(.segmented)
                            // 「封面样式」瓷砖 / 玻璃：暂时搁置，设置里不露（默认瓷砖；渲染代码和键 glassTiltStyle 保留）
                        }
                        // 玻璃封面和半折叠封面流共用这一个开关
                        Toggle("封面随手机晃动", isOn: $glassTiltFollow)
                        Toggle("鱼体质感", isOn: $glassTiltSheen)
                        HStack(spacing: 10) {
                            Text("水面反光")
                            Slider(value: $surfaceGlare, in: 0...1)
                            Text("\(Int((surfaceGlare * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        }
                        HStack(spacing: 10) {
                            Text("封面水波")
                            Slider(value: $coverRipple, in: 0...1)
                            Text("\(Int((coverRipple * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        }
                    } header: { Text("外观 · 鱼池") } footer: {
                        Text((coverUnderwater ? "有歌时专辑封面一直躺在池底，歌名歌手刻成立体字沉在封面下面，随波纹轻轻扭动、鱼从上面游过；换歌时旧的浮走、新的沉下。点水底封面打开专辑卡。半折叠时上半屏已有封面，水底这份先浮走。"
                              : "池底不放封面。")
                             + "\n封面随手机晃动：玻璃封面跟着轻轻翘起（最多 12°），半折叠封面流的专辑跟着轻轻晃（最多 8°，近大远小），一会儿自己摆正；减弱动态效果或低电量模式下不动。"
                             + "\n鱼体质感：鱼背湿润高光、鳍尾半透明透光。"
                             + "\n水面反光：天空倒影、太阳高光一起调，调低鱼和水底封面更清楚，默认 45%。")
                    }
                    Section {
                        ForEach(controller.catalog.fish) { sp in
                            Toggle(sp.name, isOn: Binding(
                                get: { fish.contains(sp.id) },
                                set: { on in if on { fish.insert(sp.id) } else { fish.remove(sp.id) } }))
                        }
                    } header: { Text("池中的鱼") } footer: {
                        Text("默认只放锦鲤；琉金、丹顶、蝶尾、水泡眼这些金鱼在这里打开。")
                    }
                    Section {
                        Toggle("开启水声", isOn: $sfxOn)
                        if sfxOn {
                            Toggle("入水声", isOn: $sfxImpact)
                            Toggle("触水声", isOn: $sfxTouch)
                            HStack(spacing: 10) {
                                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                                Slider(value: $sfxVolume, in: 0...1)
                                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                            }
                            PondSFXSoundRows()
                        }
                    } header: { Text("水声") } footer: {
                        Text("字掉进水里的「咚」、手指点水的「啵」和划水的流水声，轻轻垫在音乐下面，不受均衡器和音效影响。点一个声音立刻试听，选择即时生效；环境底声默认关。\n素材来源 Freesound CC0")
                    }
                    .id("pondSFXSection")
                    PondBeatSettingsSection()
                        .id("pondBeatSection")
                    Section {
                        Picker("默认定时", selection: $sleepTimer) {
                            ForEach(SleepTimerChoice.allCases) { Text($0.name).tag($0.rawValue) }
                        }
                        HStack(spacing: 10) {
                            Text("默认亮度")
                            Slider(value: $sleepBrightness, in: SleepMode.brightnessRange)
                            Text("\(Int((sleepBrightness * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        }
                        Toggle("显示时钟和剩余时间", isOn: $sleepClock)
                        DatePicker("夜晚模式开始时间", selection: sleepStartBinding, displayedComponents: .hourAndMinute)
                    } header: { Text("睡眠模式") } footer: {
                        Text("底栏的月亮进入。画面压暗变暖、鱼游慢、歌词不落，屏幕不自动熄灭；定时到点前 3 分钟音乐慢慢变小，停后鱼池渐黑再交还系统息屏。月亮只在开始时间到次日 05:00 之间出现；这段时间里在充电又在放歌时轻轻问一次，一晚只问一次。")
                    }
                    Section {
                        Text("自定义：把主题文件夹（theme.json + 池底图）或鱼文件夹（fish.json + 俯视透明 PNG）放进 App 的 Application Support/PondKit/Themes 或 /Fish 即可出现在这里。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .settingsCategory(.pond, shown: shown)
                Group {
                    Section {
                        Picker("播放方式", selection: $lyricMode) {
                            ForEach(LyricMode.allCases) { m in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.name)
                                    Text(m.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                .tag(m)
                            }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } header: { Text("歌词播放方式") }
                    if lyricMode == .lid {
                        Section {
                            Picker("歌词样式", selection: $lyricTemplate) {
                                ForEach(LyricTemplates.all) { t in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.name)
                                        Text(t.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .tag(t.id)
                                }
                            }
                            .pickerStyle(.inline).labelsHidden()
                            Toggle("字色取自封面", isOn: $lyricInk)
                            Toggle("字体背景", isOn: $lyricHalo)
                        } header: { Text("歌词样式") }
                        Section {
                            Picker("封面", selection: $foldCover) {
                                ForEach(FoldCoverStyle.allCases) { Text($0.name).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        } header: { Text("半折叠 · 上半屏封面") } footer: {
                            Text("完整封面 = 不裁剪，四边虚化延展；铺满裁剪 = 封面裁成上半屏大小铺满；封面流 = 放歌时当前专辑沉进下半屏水底、两侧专辑让开、中间只放当前一句歌词；在上半屏左右滑浏览专辑（不切歌），在中间那张上往下滑播放这首，停手 6 秒或点空白处回到正在放的那首；完全虚化 = 只留封面的颜色。除完全虚化外，封面会在下半屏水面投一个轻微倒影。")
                        }
                    }
                    Section {
                        Toggle("显示翻译", isOn: $lyricTrans)
                    } footer: {
                        Text("有翻译的歌（多是外文歌，翻译来自网易云等多个歌词源，需登录网易云），在玻璃盖板卡拉OK、全屏滚动歌词和卡拉OK逐字模式下，原句下面加一行小字翻译。")
                    }
                    Section {
                        Picker("衬底", selection: $backing) {
                            ForEach(LyricBacking.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } header: { Text("全屏鱼池时歌词衬底") } footer: {
                        Text("全屏时歌词压在池子上，池底花纹会让字发乱。水雾带=把歌词那一带水面压暗成一层薄雾；毛玻璃带=把那一带模糊掉。水面漂字模式不加衬底。")
                    }
                    Section("歌词字体") {
                        Picker("字体", selection: $lyricFont) {
                            Text("马善政 · 毛笔").font(.custom(AppFonts.brush, size: 20)).tag(AppFonts.brush)
                            Text("站酷小薇 · 秀气").font(.custom(AppFonts.round, size: 20)).tag(AppFonts.round)
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    Section {
                        HStack {
                            Text("虚化程度")
                            Slider(value: $flowBgBlur, in: 0...120, step: 1)
                            Text("\(Int(flowBgBlur))").monospacedDigit().frame(width: 36, alignment: .trailing)
                        }
                    } header: { Text("半折叠封面流背景") } footer: {
                        Text("上半屏 CD 架背后那张正在放的封面虚化多少。0 = 不虚化，默认 50。")
                    }
                }
                .settingsCategory(.lyrics, shown: shown)
            }
            .modifier(PondPickerEmbedded(on: embedded))
            .onAppear {   // 启动参数 POND_SFX_PAGE=1：直接滚到「水声」一节（验收 / 截图用；嵌入版同样生效）
                guard ProcessInfo.processInfo.environment["POND_SFX_PAGE"] == "1" else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { proxy.scrollTo("pondSFXSection", anchor: .top) }
            }
        }
        .onAppear {
            theme = controller.themeID
            fish = Set(controller.fishIDs)
        }
        .onChange(of: theme) { _, v in controller.setTheme(v) }
        .onChange(of: fish) { _, v in
            let ids = controller.catalog.fish.map(\.id).filter { v.contains($0) }
            controller.setFish(ids)
            UserDefaults.standard.set(ids.joined(separator: ","), forKey: PondFishStore.key)
        }
    }
}

/// 嵌进液态玻璃面板：表单底透明露出玻璃，左右留 16pt 跟面板其他页对齐。sheet 版不动系统默认样式。
private struct PondPickerEmbedded: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on {
            content.scrollContentBackground(.hidden).padding(.horizontal, 16)
        } else {
            content
        }
    }
}

/// 池中的鱼：用户勾选的品种存成逗号串。没存过 = 用主题默认（只有锦鲤）。
enum PondFishStore {
    static let key = "pondFishIDs"
    static func decode(_ s: String, catalog: PondCatalog) -> [String] {
        let want = Set(s.split(separator: ",").map(String.init))
        return catalog.fish.map(\.id).filter { want.contains($0) }
    }
}
