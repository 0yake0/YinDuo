#!/bin/bash
# 登录渠道静态检查：xor5 编码、表单字段、渠道接线。不发任何网络请求、不发短信。
set -euo pipefail
cd "$(dirname "$0")/.."
B=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge
API=Vendor/YinDuo-core/Sources/Coda/Core/API/QishuiMusicAPI.swift
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fail() { echo "✗ $1"; exit 1; }

# 1) 上游 private 成员名（桥接用 Mirror 只读取，用于 2046 验证）必须还在
for m in "private var passportSession" "private var passportDeviceID" "private var passportInstallID" "private var passportPortraitID"; do
  grep -q "$m" "$API" || fail "上游 QishuiMusicAPI 缺少 $m（YDQishui.passportMemberNames 需同步）"
done
# 2) 汽水短信必须走签名通道（QishuiMusicAPI.send + /passport/web/），不得裸发
grep -q 'path: "/passport/web/send_code/"' $B/YinDuoQishui.swift || fail "send_code 未走 passport 路径"
grep -q 'path: "/passport/web/sms_login/"' $B/YinDuoQishui.swift || fail "sms_login 未走 passport 路径"
grep -q 'flow.send(host: .pc' $B/YinDuoQishui.swift || fail "未用 QishuiMusicAPI.send(host: .pc)"
! grep -qE 'URLSession|curl' $B/YinDuoQishui.swift $B/YDLoginForms.swift $B/YDQQLogin.swift 2>/dev/null || \
  { grep -n 'URLSession' $B/YDLoginForms.swift $B/YDQQLogin.swift && fail "登录桥里出现裸发"; } || true
grep -q 'QishuiMusicAPI.loginCredentials(sessionID:' $B/YinDuoQishui.swift || fail "短信登录未复用 loginCredentials"
grep -q 'transport.verify(decision' $B/YinDuoQishui.swift || fail "2046 未接上游验证组件"
# 3) QQ 三渠道 + 存账号
for s in "QQMusicAdditionalLogin.wechat(" "QQMusicAdditionalLogin.createMusicAppQR()" "QQMusicAdditionalLogin.waitMusicApp(" "auth.fetchQRCode()" "MusicAccountManager.shared.addAccount(provider: .qq" "QRLoginForeground.wait()"; do
  grep -qF "$s" $B/YDQQLogin.swift || fail "YDQQLogin 缺少 $s"
done

# 3b) App 界面接线：汽水「扫码/手机号」、QQ 四分段、键盘类型、入口都挂上
grep -q 'YDQishui.shared.sendSmsCode' App/MusicSheet.swift || fail "汽水手机号页未调 sendSmsCode"
grep -q 'YDQishui.shared.smsLogin' App/MusicSheet.swift || fail "汽水手机号页未调 smsLogin"
grep -q '.keyboardType(.numberPad)' App/MusicSheet.swift || fail "手机号框缺 numberPad"
grep -q '.textContentType(.oneTimeCode)' App/MusicSheet.swift || fail "验证码框缺 oneTimeCode"
grep -q '秒后重发' App/MusicSheet.swift || fail "获取验证码缺倒计时"
grep -q 'foregroundStyle(.red)' App/MusicSheet.swift || fail "错误未显示红字"
grep -q 'YDQQChannel.allCases' App/PanelTabs.swift || fail "QQ 渠道分段未接"
grep -q 'YDQQLogin.shared.scanLogin' App/PanelTabs.swift || fail "QQ 扫码未走 YDQQLogin"
grep -q 'YDQQLogin.shared.sendPhoneCode' App/PanelTabs.swift || fail "QQ 手机号未接"
grep -q 'canResume(channel)' App/PanelTabs.swift || fail "QQ 回前台未续等同一张码"
for f in App/PanelTabs.swift App/Aggregate/AggMinePage.swift; do
  grep -q 'QQLoginPane()' $f || fail "$f 的 QQ 入口没换成 QQLoginPane"
  grep -q 'QRLoginPane()' $f || fail "$f 的汽水入口缺 QRLoginPane"
done

# 4) 表单格式单测（纯 Foundation，抽出 YDLoginForms 单独编译）
cp $B/YDLoginForms.swift "$TMP/forms.swift"
cat > "$TMP/main.swift" <<'EOF'
import Foundation
var n = 0
func check(_ ok: Bool, _ what: String) { precondition(ok, what); n += 1 }
typealias F = YDLoginForms
check(F.xor5("+86 ") == "2e3d3325", "xor5(+86 )")
check(F.xor5("24") == "3731", "xor5(24)")
check(F.xor5("0") == "35", "xor5(0)")
check(F.qishuiMobile("138 0013 8000") == "+86 13800138000", "mobile 格式")
check(F.qishuiMobile("2380013800") == nil && F.qishuiMobile("23800138000") == nil, "非法号拒绝")
let send = F.qishuiSendCodeForm(mobile: "+86 13800138000")
check(Set(send.keys) == ["is6Digits", "mix_mode", "mobile", "type", "fixed_mix_mode"], "send_code 字段")
check(send["mobile"] == F.xor5("+86 13800138000") && send["type"] == "3731" && send["is6Digits"] == "1", "send_code 值")
let login = F.qishuiSmsLoginForm(mobile: "+86 13800138000", code: "123456")
check(Set(login.keys) == ["service", "mix_mode", "mobile", "code", "fixed_mix_mode"], "sms_login 字段")
check(login["service"] == "https://api.qishui.com" && login["code"] == F.xor5("123456"), "sms_login 值")
check(Set(F.qqSendCodeParams(phone: "13800138000").keys) == ["tmeAppid", "areaCode", "phoneNo"], "QQ 发码字段")
check(Set(F.qqPhoneLoginParams(phone: "1", code: "2").keys) == ["phoneNo", "code", "loginMode"], "QQ 登录字段")
check(F.qqPhoneLoginComm["tmeLoginType"] as? Int == 0 && F.qqSendCodeComm["tmeLoginMethod"] as? Int == 3, "QQ comm")
check(F.trailingCode("QQ 音乐 Login 失败（20271）") == 20271, "错误码解析")
check(F.qqPhoneMessage(code: 20276).contains("20276"), "错误文案带码")
check(F.smsCode("12 34 56") == "123456" && F.smsCode("12") == nil, "验证码校验")
check(F.maskedPhone("13800138000") == "138****8000", "号码打码")
print("登录渠道：\(n) 项通过")
EOF
swiftc -O "$TMP/forms.swift" "$TMP/main.swift" -o "$TMP/t" 2>&1 | grep -v warning || true
"$TMP/t"
