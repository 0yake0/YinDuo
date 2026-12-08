<p align="center">
  <img src="docs/brand/app-icon.png" width="128" alt="音多图标">
</p>

<h1 align="center">音多 · 音乐本无门户</h1>

<p align="center">多个音乐平台聚合在一个 App 里（目前支持汽水 · 网易云 · QQ · 酷狗 · 波点，还会继续增加），歌词落进一池会游的金鱼。原生 SwiftUI + Metal，开源免费，非官方。</p>

> ⭐ **点个 Star，再关注 [@81199000](https://github.com/81199000)，避免走失。** 官网 **[oneduo.app](https://oneduo.app)** 是长期固定入口，以后仓库再搬家也能从官网找到。

## 同系列项目

- **[YinDuo 音多](https://github.com/81199000/YinDuo)**（本项目）：多平台音乐聚合播放器，鱼池动画 + 歌词盖板，搜索、日推、歌单、下载都在一处。
- **[DouDuo](https://github.com/81199000/DouDuo)**：第三方抖音客户端，原生 SwiftUI，适配折叠屏内屏 / iPad，推荐、评论、私信、直播都能用。
- **[GuoDuo](https://github.com/81199000/GuoDuo)**：红果短剧第三方客户端，原生播放，适配折叠屏 / iPad，和 GuoDuo TV 联动。
- **[GuoDuo TV](https://github.com/81199000/GuoDuo-TV)**：GuoDuo 的安卓电视 / 投影仪版：遥控器刷剧，手机扫码当遥控器，和手机版互相接着看。
- **[一键签 OneDuo](https://github.com/81199000/OneDuo)**：Windows / Mac 装机工具，用自己的 Apple ID 免费把上面这些 App 签名装到手机，到期自动续签、有新版自动更新。
- 官网 **[oneduo.app](https://oneduo.app)**：所有项目的统一下载入口。

<p align="center">
  <img src="docs/screenshots/pond.jpg" width="32%" alt="展开：歌词逐字落进鱼池">
  <img src="docs/screenshots/fold.jpg" width="32%" alt="半折叠：上半屏封面歌词，下半屏鱼池">
  <img src="docs/screenshots/today.jpg" width="32%" alt="今天：各平台每日推荐融合">
</p>

<p align="center">
  <img src="docs/assets/goldfish/ryukin_white.png" width="24%" alt="琉金">
  <img src="docs/assets/goldfish/tancho_white.png" width="24%" alt="丹顶">
  <img src="docs/assets/goldfish/butterfly_white.png" width="24%" alt="蝶尾">
  <img src="docs/assets/goldfish/bubbleeye_white.png" width="24%" alt="水泡眼">
</p>

## 功能

**多平台聚合**（底栏上拉展开面板：今天 / 搜索 / 歌手 / 我的 / 设置）
- **今天**：各家每日推荐交错去重的融合日推、歌单与电台货架混排，最下面是歌单广场和排行榜。
- **搜索**：一次搜所有已登录的平台，结果按平台色点标出来源；联想词、热搜、搜索历史。
- **歌手**：关注的歌手跨平台汇总，歌手页、专辑页直达。
- **我的**：按平台分区的歌单 / 收藏专辑 / 关注歌手 / 最近播放，平台顺序和开关可调。
- **播放源音质优先**：同一首歌同时问各个已登录平台能给的最高可播音质，取最高档；也可以在专辑卡上手动换源。红心跨平台同步。
- **登录才算源、退出清空痕迹**：哪家没登录就不拿它当音源；退出某家，它的缓存、搜索会话、待播里它的歌都会被清理或改用别家。

**鱼池**
- Metal 渲染的水面、焦散和池底，金鱼（琉金 / 丹顶 / 蝶尾 / 水泡眼）和锦鲤会游、会转身、会吃落下来的歌词；点一下水面会起涟漪、惊动附近的鱼。
- 音乐频谱带动水面：重拍起涟漪、人声让焦散发亮，暂停后水面慢慢收平。
- 水声：入水 / 点水 / 鱼吃字 / 划水 / 环境底声，每个槽位都有多种声音可选（素材全部来自 Freesound CC0）。
- 汽水「听歌模式」可以给鱼池染上该模式的主色。

**歌词**
- 歌词盖板：顶部一块系统液态玻璃只显示歌词，唱完的字掉进池子；另有空中坠落、卡拉 OK 逐字、滚动歌词、水面漂字等播放方式。
- 逐字歌词（QQ / 酷狗 / 网易云），可显示翻译。

**播放**
- 切歌过渡：关 / 短 / 2s / 4s / 8s 等功率淡入淡出。
- 待播清单与长按菜单（下一首播放、去歌手页 / 专辑页）。
- 下载：单曲下载、歌单多选批量下载、下载管理，可选音质上限。
- 秒开：放过的歌在本地留一份缓存，冷启动先放缓存，不用等网络。
- 听歌模式：点底栏黑胶，鱼池整块停掉省电，只留歌词。
- 睡眠定时、10 段均衡器、外放增强、汽水音效（需要汽水音效内核，见下文「构建」）。

**登录**
- 浏览器登录：手机开一个局域网网页，在电脑浏览器里打开地址，各家官方二维码直接在电脑上显示，用对应 App 扫码即可。账号凭证只存在手机本机。

## 构建

需要 macOS + Xcode 26（iOS 17 SDK 以上）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
brew install xcodegen
git clone --recursive https://github.com/81199000/YinDuo.git
cd YinDuo
./scripts/bootstrap.sh        # 拉子模块、装 git 钩子、生成 YinDuo.xcodeproj
open YinDuo.xcodeproj
```

- `YinDuo.xcodeproj` 不入库，由 `project.yml` 生成；之后用 `scripts/gen-project.sh` 重新生成（切分支、合并时 git 钩子会自动跑）。
- 模拟器编译（核心里有只支持 arm64 的组件，需要带 `ARCHS=arm64`）：
  ```bash
  xcodebuild -project YinDuo.xcodeproj -scheme YinDuo -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO ARCHS=arm64
  ```
- 真机签名：`project.yml` 里的 `DEVELOPMENT_TEAM` 留空，编译时传自己的 Team ID，例如 `xcodebuild ... DEVELOPMENT_TEAM=<你的 Team ID>`，或在 Xcode 里选自己的团队。
- **汽水音效内核不随源码发布**。它是可选依赖（`Packages/QishuiTuner`）：缺少时 `scripts/gen-project.sh` 自动跳过，App 里的汽水音效自动关闭并显示「此版本未包含汽水音效内核」，其余功能照常。
- 纯逻辑单测：`scripts/test-*.sh`（不需要真机，大部分也不需要模拟器）。

## 免责声明

> 本声明说明项目意图与边界，**不构成法律意见，也不能免除法律责任**；它不能替代权利人的授权。

- **非官方、无授权**：本项目是个人学习与技术研究用的第三方客户端，与汽水音乐、网易云音乐、QQ 音乐、酷狗音乐、波点音乐及其运营公司**没有任何隶属、合作或授权关系**。各平台名称、商标归其权利人所有，本项目仅作描述性提及。
- **只用官方网页接口给的普通音频**：音多只调用各平台官方网页接口，播放的都是平台下发给你账号的普通音频文件；**不破解 mflac / mgg 等任何加密格式**，不绕过会员、付费或地区限制。
- **不提供、不存储、不分发内容**：本仓库和 App 不包含、不提供任何受版权保护的音乐。歌曲、歌词、封面的版权归各平台及权利人所有。下载功能只把你账号本就能播放的文件存在你自己的手机上。
- **账号与使用责任**：使用需要你自己的平台账号登录，请遵守各平台用户协议和所在地法律；**禁止**用于商业用途、批量抓取、二次分发及其他侵害他人权益的行为。账号受限、数据丢失等后果由使用者自行承担。
- **无担保**：软件按「现状」提供，不保证可用性、稳定性或适用于特定目的；平台接口改版或风控可能导致功能随时失效。
- **侵权处理**：如权利人认为本项目侵犯其权益，请通过 Issue 告知，核实后会删除相关内容。

## 致谢

- **[Coda](https://github.com/Wow-CaiCai/Coda)**（AGPL-3.0-or-later）：音多的音乐核心（各平台接口、登录、播放、歌词解析）基于 Coda，以子模块 `Vendor/YinDuo-core` 引入；Coda 自己引用的上游项目见其 README。
- 字体 **马善政楷书**、**站酷小薇**：SIL Open Font License 1.1，见 `App/Fonts/OFL.txt`。
- 鱼池水声素材来自 **[Freesound](https://freesound.org)**，全部为 CC0，逐条出处见 `App/Resources/Sounds/CREDITS.txt`。

## License

[AGPL-3.0-or-later](LICENSE)。音多链接了以 AGPL-3.0-or-later 发布的 Coda 核心，整个项目按 AGPL-3.0-or-later 发布；修改后对外提供（包括通过网络提供）时，需要同样开放源代码。
