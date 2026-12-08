#!/bin/bash
# 汽水听歌模式单测：
# ① 鱼池染色核心（Packages/PondKit/.../PondMood.swift：缓入缓出、模式间换色不跳、只调色相不改亮度、退出恢复原样）；
# ② 上游配色表（ListeningModeMood）每种模式都有 4 色且主色稳定；
# ③ 模式行过滤（去掉「默认推荐」，保留顺序）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/listening-mode.XXXXXX")
trap 'rm -rf "$work"' EXIT

# ① 染色核心：PondTheme（数据）+ PondMood（逻辑）原样编译。
cp Packages/PondKit/Sources/PondKit/Catalog/PondTheme.swift "$work/PondTheme.swift"
cp Packages/PondKit/Sources/PondKit/Catalog/PondMood.swift "$work/PondMood.swift"
grep -q '// MARK: - 染色核心结束' "$work/PondMood.swift" || { echo "缺少染色核心"; exit 1; }

# ② 上游配色表：只摘 ListeningModeMood 结构体（SwiftUI.Color 在 macOS 上可用）。
src=Vendor/YinDuo-core/Sources/Coda/Features/Home/ListeningModeCard.swift
start=$(grep -n '^struct ListeningModeMood' "$src" | cut -d: -f1)
end=$(awk -v s="$start" 'NR>s && /^}/ {print NR; exit}' "$src")
{ echo 'import SwiftUI'; sed -n "${start},${end}p" "$src"; } > "$work/Mood.swift"

# ③ 模式过滤：桥接里的 visible() 规则（默认推荐 id = "default"）。
grep -q 'scenes.filter { $0.id != QishuiListeningScene.defaultRecommendation.id }' \
  Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDListeningMode.swift || { echo "桥接过滤规则变了，同步改单测"; exit 1; }

cat > "$work/main.swift" <<'SWIFT'
import simd
import SwiftUI
var passed = 0
func check(_ ok: Bool, _ msg: String) { if !ok { print("✗ 失败：" + msg); exit(1) }; passed += 1 }
func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ e: Float = 0.003) -> Bool { simd_length(a - b) < e }
func lum(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3<Float>(0.299, 0.587, 0.114)) }
func run(_ f: inout PondMoodFade, seconds: Double) { var t = 0.0; while t < seconds { _ = f.step(dt: 1.0 / 60); t += 1.0 / 60 } }

// ① 染色缓动
var f = PondMoodFade()
check(!f.step(dt: 1.0 / 60), "没设模式时每帧不重算主题")
let green: SIMD3<Float> = [0.09, 0.66, 0.23], night: SIMD3<Float> = [0.23, 0.25, 0.85]
f.set(green)
check(f.step(dt: 1.0 / 60) && f.level > 0 && f.level < 0.05, "进模式：第一帧只染一点点（缓入）")
check(near(f.shown, green), "从不染开始直接定色，只缓强度")
run(&f, seconds: 3)
check(f.level == f.strength && abs(f.strength - 0.4) < 1e-6, "3 秒内到默认强度 0.4（轻微）")
check(!f.step(dt: 1.0 / 60), "到位后不再每帧重算")
f.set(night); _ = f.step(dt: 1.0 / 60)
check(!near(f.shown, night) && !near(f.shown, green), "模式之间换色是过渡，不跳色")
run(&f, seconds: 4)
check(near(f.shown, night), "换色最终到新模式主色")
f.set(nil); run(&f, seconds: 4)
check(f.level == 0, "退出模式：染色完全退掉")
f.strength = 0.6; f.set(green); run(&f, seconds: 4)
check(abs(f.level - 0.6) < 1e-6, "设置里的强度生效")

// 主题参数：只染色相
var t = PondTheme(id: "t", name: "t")
let same = t.moodTinted(green, 0)
check(same.waterTint == t.waterTint && same.lightColor == t.lightColor && same.deepColor == t.deepColor, "k=0 原样（恢复后跟原主题完全一致）")
let tinted = t.moodTinted(green, 0.4)
check(abs(lum(tinted.waterTint) - lum(t.waterTint)) < 0.02, "水色明度不变，只换色相（池底照片亮度不变）")
check(tinted.waterTint.y / tinted.waterTint.z > t.waterTint.y / t.waterTint.z, "绿色模式：水色往绿偏")
check(tinted.id == t.id && tinted.bed == t.bed && tinted.caustics == t.caustics, "不换主题、不换贴图、焦散强度不变（只是焦散光色变）")
let full = t.moodTinted([1, 0, 0], 1)
check(full.waterTint.min() >= 0 && full.waterTint.max() <= 1.4, "纯红满强度也不溢出")
check(full.waterTint.y > 0.25 && full.waterTint.z > 0.25, "满强度也只是偏色：绿 / 蓝通道还留着，不会整池纯红")
t.waterTint = [0, 0, 0]
check(t.moodTinted(green, 0.4).waterTint.max() < 0.01, "黑色吸收色不会被染亮")

// ② 上游配色表：汽水 14 组情绪，常见模式都有 4 色、主色稳定
let modes = ["fresh", "familiar", "scene_mode_rain", "scene_mode_focus", "scene_mode_sport", "scene_mode_chill",
             "scene_mode_ktv", "scene_mode_happy", "scene_mode_folk", "scene_mode_chinese_style", "scene_mode_emo",
             "scene_mode_beach", "scene_mode_commute", "scene_mode_bedtime", "scene_mode_electronic", "brand_new_mode"]
for m in modes { check(ListeningModeMood(mode: m).palette.count == 4, "\(m) 有四色") }
check(ListeningModeMood(mode: "scene_mode_rain") == ListeningModeMood(mode: "rain"), "带不带 scene_mode_ 前缀同一套色")
check(ListeningModeMood(mode: "brand_new_mode") == ListeningModeMood(mode: "brand_new_mode"), "汽水新加的模式配色稳定")
check(ListeningModeMood(mode: "scene_mode_sport").palette[0] != ListeningModeMood(mode: "scene_mode_rain").palette[0], "不同情绪主色不同")

// ③ 过滤规则
let ids = ["default", "familiar", "fresh", "scene_mode_rain"]
let shown = ids.filter { $0 != "default" }
check(shown == ["familiar", "fresh", "scene_mode_rain"], "去掉默认推荐，保留汽水顺序")
print("听歌模式：\(passed) 项通过")
SWIFT
swiftc -O -o "$work/check" "$work/PondTheme.swift" "$work/PondMood.swift" "$work/Mood.swift" "$work/main.swift" 2>&1 | grep -v warning || true
"$work/check"
