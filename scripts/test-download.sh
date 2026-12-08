#!/bin/bash
# 下载：来源说明文案、音质上限逐档降、档名、预计大小、大小文案 单测。
# 抽 Vendor/.../YinDuoBridge/YDDownload.swift 里「纯函数」段编译跑，不碰网络和 App 数据。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/download.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDDownload.swift').read_text()
start = s.find('    // MARK: 纯函数（')
end = s.find('    // MARK: 纯函数 end')
assert start >= 0 and end > start, '缺少纯函数段'
tests = r'''
typealias S = Pure
var n = 0
func check(_ ok: Bool, _ what: String) { precondition(ok, what); n += 1 }
// 来源说明
check(S.noteText(origin: "qq", platform: "qq", encrypted: false) == "", "自己平台不写说明")
check(S.noteText(origin: "qishui", platform: "qq", encrypted: true) == "该平台加密，已改用QQ", "汽水加密改用 QQ")
check(S.noteText(origin: "kugou", platform: "netease", encrypted: true) == "该平台加密，已改用网易云", "酷狗加密改用网易云")
check(S.noteText(origin: "bodian", platform: "kugou", encrypted: false) == "波点无可下载文件，已改用酷狗", "没普通文件改用")
check(S.noteText(origin: "qq", platform: "", encrypted: false) == "无可用源", "都没有")
check(S.noteText(origin: "qishui", platform: "", encrypted: true) == "无可用源", "加密且无别家")
// 音质上限：从上限往下逐档要，绝不超过上限
check(S.levelNames(atMost: "hires") == ["hires", "lossless", "exhigh", "standard"], "Hi-Res 上限")
check(S.levelNames(atMost: "lossless") == ["lossless", "exhigh", "standard"], "无损上限不要 Hi-Res")
check(S.levelNames(atMost: "exhigh") == ["exhigh", "standard"], "极高上限")
check(S.levelNames(atMost: "standard") == ["standard"], "标准上限")
check(S.levelNames(atMost: "???") == ["lossless", "exhigh", "standard"], "未知上限按无损")
// 档名
check(S.qualityName("standard") == "标准" && S.qualityName("exhigh") == "极高", "标准/极高")
check(S.qualityName("lossless") == "无损" && S.qualityName("hires") == "Hi-Res" && S.qualityName("jymaster") == "Hi-Res", "无损/Hi-Res")
check(S.qualityName("") == "—", "未知档")
// 预计大小：码率 × 时长
check(S.estimatedBytes(duration: 240, quality: "exhigh") == 9_600_000, "320k × 4 分钟")
check(S.estimatedBytes(duration: 200, quality: "lossless") == 22_500_000, "900k × 200s")
check(S.estimatedBytes(duration: 100, quality: "standard") == 1_600_000, "128k × 100s")
check(S.estimatedBytes(duration: -5, quality: "hires") == 0, "负时长按 0")
check(S.estimatedBytes(duration: 10, quality: "?") == 400_000, "未知档按 320k")
// 大小文案
check(S.sizeText(0) == "0.0 MB", "0")
check(S.sizeText(9_600_000) == "9.2 MB", "MB 一位小数")
check(S.sizeText(150 * 1_048_576) == "150 MB", "≥100MB 取整")
check(S.sizeText(1536 * 1_048_576) == "1.5 GB", "GB")
// 整文件校验：QQ flac 末尾杂数据（实测少 4096 帧）容忍，缺 1 秒以上判坏
check(S.tailTolerated(missing: 0, sampleRate: 44_100), "解完全部")
check(S.tailTolerated(missing: 4_096, sampleRate: 44_100), "末帧读不出（QQ flac 实测）")
check(!S.tailTolerated(missing: 44_101, sampleRate: 44_100), "缺 1 秒以上判坏")
check(!S.tailTolerated(missing: -1, sampleRate: 44_100), "多出来的不算")
check(S.durationMatches(decoded: 234.8, expected: 234), "时长对得上")
check(S.durationMatches(decoded: 320, expected: 327), "长歌 3% 内")
check(!S.durationMatches(decoded: 30, expected: 234), "试听片段判坏")
print("下载：\(n) 项通过")
'''
body = s[start:end].replace('public nonisolated static', 'static').replace('nonisolated static', 'static')
Path(sys.argv[1]).write_text('import Foundation\nenum Pure {\n' + body + '}\n' + tests)
PY
swift "$work/main.swift"
