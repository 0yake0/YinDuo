#!/bin/bash
# 鱼池默认只放锦鲤，金鱼要在设置里打开；开源版不带性能调试。
cd "$(dirname "$0")/.." || exit 1
fail=0
for t in Packages/PondKit/Sources/PondKit/Assets/Themes/*/theme.json; do
  grep -q '"defaultFish": \["kohaku", "ogon", "showa", "shusui"\]' "$t" || { echo "FAIL 默认鱼不是只有锦鲤: $t"; fail=1; }
done
grep -q 'PondFishStore.key' App/PondPicker.swift || { echo "FAIL 设置里勾的鱼没存"; fail=1; }
grep -q 'PondFishStore.decode' App/YinDuoApp.swift || { echo "FAIL 启动没读回勾选的鱼"; fail=1; }
for f in App/PerfHUD.swift App/PerfProbe.swift App/HeatProbe.swift App/MainSampler.swift; do
  [ -e "$f" ] && { echo "FAIL 调试文件还在: $f"; fail=1; }
done
grep -rqE 'perfHUD|POND_DIAG|YD_DEBUG|case \.debug' App Packages/PondKit/Sources && { echo "FAIL 还有调试开关"; fail=1; }
[ $fail = 0 ] && echo "PASS 默认锦鲤 + 无调试"
exit $fail
