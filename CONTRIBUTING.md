# 音多（YinDuo）开发约定

给贡献者看的。照下面做，改动不容易互相覆盖，也不会把主干搞坏。

## 分支与提交

1. 从最新 `main` 开功能分支，一个改动一个分支：
   ```bash
   git fetch origin
   git switch -c <功能简称> origin/main
   ./scripts/bootstrap.sh        # 拉子模块、装 git 钩子、生成 YinDuo.xcodeproj
   ```
2. 只改和本次改动相关的文件，不顺手重构别的区域。
3. 新加的类型、函数、常量带功能前缀（如 `rollerGearAngle`），避免和其它分支撞名。
4. 只 `git add <改过的文件>`，不要 `git add -A`。提交信息用中文：`feat/fix(模块): 一句话`。
5. 通过 Pull Request 合入 `main`。

## 工程文件和版本号

- `YinDuo.xcodeproj` 不入库，由 `project.yml` 用 xcodegen 生成。git 钩子会在切分支、合并后自动重新生成；手动生成用 `scripts/gen-project.sh`。
- 加文件不用改工程，放进 `App/` 重新生成即可。
- 汽水音效内核 `Packages/QishuiTuner` 是可选依赖，不随源码发布：`scripts/gen-project.sh` 检测到这个目录才把它加进工程；没有时 `App/QishuiTunerNode.swift` 走直通实现，汽水音效自动关闭。两种状态都要能编译。
- 不要改 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`。build 号编译时按主线提交数自动写入，对外版本号只在发版时改。
- `DEVELOPMENT_TEAM` 在 `project.yml` 里留空，真机签名用命令行传 `DEVELOPMENT_TEAM=<你的 Team ID>`，不要把自己的 Team ID 提交进来。

## 提交前自检

```bash
# 模拟器编译（MainSampler 只支持 arm64，必须带 ARCHS=arm64）
xcodebuild -project YinDuo.xcodeproj -scheme YinDuo -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO ARCHS=arm64 \
  | grep -E "error:|BUILD (SUCC|FAIL)"
bash scripts/test-capsule-paging.sh                       # 其它 scripts/test-*.sh 按改动范围跑
SIM=<模拟器 UDID> scripts/sim-preview.sh build/shot.png   # 装进模拟器并截屏，界面改动请附截图
```
模拟器用完 `xcrun simctl shutdown <UDID>`。PR 说明里写清：改了哪些文件、编译和单测结果、截图、哪些没验证。

## 文件分区

| 区域 | 文件 |
|---|---|
| 底栏与歌曲胶囊、滚轮、播放键 | `App/MusicDock.swift` |
| 黑胶碟、唱臂 | `App/DockVinyl.swift` |
| 专辑卡、评论 | `App/AlbumCard.swift` |
| 进度条、封面缩略图 | `App/Scrubber.swift` |
| 展开面板骨架与通用行 | `App/MusicPanel.swift` |
| 今天 / 搜索 / 歌手 / 我的 | `App/PanelTabs.swift`、`App/Aggregate/` |
| 设置、关于 | `App/Aggregate/AggSettingsPage.swift`、`App/Settings/` |
| 音质、音效、均衡器 | `App/EffectsSheet.swift`、`App/QishuiTunerNode.swift` |
| 歌词盖板与歌词样式 | `App/LyricLid.swift`、`App/LyricModes.swift`、`App/SkyLyrics.swift` |
| 顶部面板 | `App/TopPanel.swift` |
| 播放与数据 | `App/YinDuoApp.swift`、`App/Song.swift`、`App/EffectPlayer.swift`、`App/QishuiSource.swift` |
| 鱼池（Metal 渲染、鱼、主题） | `Packages/PondKit` |

## 约束

- `Vendor/YinDuo-core`（基于 Coda 的音乐核心）里上游原有文件不改；音多需要的能力放在它的 `Sources/Coda/YinDuoBridge/` 桥接层，或在 `App/`、`Packages/` 里包一层。
- App 名固定「音多」。歌词盖板满宽，上沿直角、下沿圆角。玻璃效果用系统液态玻璃（`liquidGlass`），不自己画。
- 设置项的 AppStorage / UserDefaults 键名不改，改了用户升级后设置会丢。
- 不做任何破解版权加密的事。
