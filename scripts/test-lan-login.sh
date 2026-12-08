#!/bin/bash
# 局域网「电脑扫码登录」服务（_yinduo-login._tcp）验收：
#   1) 静态接线检查：只转调现成登录桥接、不另写登录逻辑、Info.plist 两项权限
#   2) YDLanHTTP 离线单测（请求解析 + 各接口 JSON 形状）
#   3) 模拟器实跑：YD_LAN=1 打开页面 → dns-sd 发现服务 → curl /api/info、/api/qr、/api/qr/poll（各平台匿名出码）
# 不登录真账号、不发短信。用法：scripts/test-lan-login.sh [--static]
# 第 3 步要指定模拟器：SIM=<UDID> scripts/test-lan-login.sh。本脚本启动的模拟器跑完自动 shutdown。
set -euo pipefail
cd "$(dirname "$0")/.."
B=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge
L=$B/YDLanLogin.swift
SIM=${SIM:-}
OUT=${OUT:-build/lan-login}
TMP=$(mktemp -d); BROWSE=""
cleanup() {
  [ -n "$BROWSE" ] && kill "$BROWSE" 2>/dev/null || true
  rm -rf "$TMP"
  [ "${BOOTED:-0}" = 1 ] && xcrun simctl shutdown "$SIM" >/dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "✗ $1"; exit 1; }
n=0; ok() { n=$((n+1)); echo "✓ $1"; }

# ---------- 1) 静态接线 ----------
grep -q 'import Network' $L || fail "没用 Network.framework"
grep -q 'NWListener(' $L || fail "没用 NWListener"
grep -q 'NWListener.Service(' $L || fail "没注册 Bonjour"
grep -q 'serviceType = "_yinduo-login._tcp"' $B/YDLanHTTP.swift || fail "服务类型不对"
grep -q 'defaultPort: UInt16 = 8899' $B/YDLanHTTP.swift || fail "默认端口不是 8899"
grep -q 'EADDRINUSE' $L || fail "8899 被占时没回退到系统分配端口"
grep -q 'lifetime: TimeInterval = 10 \* 60' $B/YDLanHTTP.swift || fail "没有 10 分钟自动关闭"
for s in 'YDQishui.shared.startQRLogin()' 'YDQishui.shared.pollQRLogin(token:' 'YDPlatforms.shared.startQRLogin(' \
         'YDPlatforms.shared.pollQRLogin(' 'YDQishui.shared.sendSmsCode(' 'YDQishui.shared.smsLogin(' 'YDQQLogin.shared.scanLogin('; do
  grep -qF "$s" $L || fail "YDLanLogin 没转调 $s"
done
# 不另写登录逻辑：服务里不出现账号表写入 / 凭证字段 / 直接网络请求
! grep -v '^ *//' $L | grep -nE 'MusicAccountManager|addAccount|credentials|exportedCredentials|URLSession|cookie' || fail "YDLanLogin 里不该自己存账号或碰凭证"
for k in NSLocalNetworkUsageDescription NSBonjourServices; do grep -q "$k" project.yml || fail "project.yml 缺 $k"; done
grep -q '_yinduo-login._tcp' App/Info.plist || fail "Info.plist 没有 NSBonjourServices（改完 project.yml 要跑 xcodegen）"
grep -q 'isIdleTimerDisabled = true' App/LanLoginPage.swift || fail "页面没保持亮屏"
grep -q 'lan.stop()' App/LanLoginPage.swift || fail "页面关闭没停服务"
grep -q '在电脑浏览器里扫码登录' App/LanLoginPage.swift || fail "页面标题不对"
grep -q 'LanLoginEntryRow()' App/Aggregate/AggMinePage.swift || fail "聚合「我的」账号区没有入口"
grep -q 'LanLoginEntryRow()' App/PanelTabs.swift || fail "经典「我的」账号区没有入口"
grep -q 'LanLoginHost()' App/YinDuoApp.swift || fail "根视图没挂 LanLoginHost（首次自动弹）"
ok "静态接线"

# ---------- 2) YDLanHTTP 离线单测 ----------
cp $B/YDLanHTTP.swift "$TMP/http.swift"
cat > "$TMP/main.swift" <<'EOF'
import Foundation
var n = 0
func check(_ ok: Bool, _ what: String) { precondition(ok, what); n += 1 }
func obj(_ d: Data) -> [String: Any] {
    let s = String(decoding: d, as: UTF8.self)
    let body = s.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
    return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
}
// 解析
let get = Data("GET /api/qr/poll?platform=qq&token=a%2Bb HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
guard case .done(let g, let used) = YDLanRequest.parse(get) else { fatalError("GET 解析") }
check(g.method == "GET" && g.path == "/api/qr/poll" && g.query["platform"] == "qq" && g.query["token"] == "a+b" && used == get.count, "GET 路径与查询串")
let body = #"{"platform":"qq","channel":"wechat"}"#
let post = Data("POST /api/qr HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
check(YDLanRequest.parse(post.prefix(post.count - 3)) == .needMore, "正文没收完要等")
guard case .done(let p, _) = YDLanRequest.parse(post) else { fatalError("POST 解析") }
check(p.json["platform"] as? String == "qq" && p.json["channel"] as? String == "wechat" && p.headers["content-type"] == "application/json", "POST JSON")
check(YDLanRequest.parse(Data("GET /\r\n\r\n".utf8)) == .bad, "坏请求行")
check(YDLanRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n".utf8)) == .bad, "正文超限")
check(YDLanRequest.parse(Data("GET / HTTP/1.1\r\nHost: x".utf8)) == .needMore, "头没收完要等")
// 应答
let r = String(decoding: YDLanResponse.json(200, ["a": 1]), as: UTF8.self)
check(r.hasPrefix("HTTP/1.1 200 OK\r\n") && r.contains("Content-Type: application/json; charset=utf-8") && r.contains("Access-Control-Allow-Origin: *") && r.contains("Content-Length: 7"), "应答头")
check(String(decoding: YDLanResponse.preflight, as: UTF8.self).hasPrefix("HTTP/1.1 204"), "CORS 预检")
let info = obj(YDLanResponse.json(200, YDLanResponse.info(build: "95", device: "示例-iPhone", platforms: YDLanProtocol.platforms.map { ($0.id, $0.name, $0.id == "qq", $0.id == "qq" ? "示例用户" : nil) })))
let plats = info["platforms"] as? [[String: Any]] ?? []
check(info["app"] as? String == "音多" && info["build"] as? String == "95" && info["device"] as? String == "示例-iPhone", "info 顶层")
check(plats.map { $0["id"] as? String ?? "" } == ["qishui", "netease", "qq", "kugou", "bodian"], "info 五家顺序")
check(plats[0]["nickname"] is NSNull && plats[0]["loggedIn"] as? Bool == false && plats[2]["nickname"] as? String == "示例用户", "info 平台字段")
let qr = obj(YDLanResponse.json(200, YDLanResponse.qr(token: "t", payload: nil, image: Data([1, 2]), expiresAt: Date(timeIntervalSince1970: 100))))
check(qr["payload"] is NSNull && qr["image"] as? String == "AQI=" && qr["expiresAt"] as? Int == 100 && qr["token"] as? String == "t", "qr 字段（image 二选一）")
let poll = obj(YDLanResponse.json(200, YDLanResponse.poll(state: "waiting")))
check(Set(poll.keys) == ["state", "nickname", "message"] && poll["nickname"] is NSNull, "poll 字段")
check(obj(YDLanResponse.json(200, YDLanResponse.smsSent(retry: 60)))["retry"] as? Int == 60, "sms send ok")
let bad = obj(YDLanResponse.json(200, YDLanResponse.failure("x", code: 1105)))
check(bad["ok"] as? Bool == false && bad["code"] as? Int == 1105, "sms send 失败形状")
check(YDLanProtocol.instanceName(device: "示例-iPhone") == "音多-示例-iPhone" && YDLanProtocol.txtRecord(build: "95") == ["v": "1", "build": "95"], "实例名与 TXT")
print("YDLanHTTP：\(n) 项通过")
EOF
swiftc -O "$TMP/http.swift" "$TMP/main.swift" -o "$TMP/t" 2>&1 | grep -v warning || true
"$TMP/t"; ok "YDLanHTTP 单测"
[ "${1:-}" = "--static" ] && { echo "静态检查 $n 组通过"; exit 0; }

# ---------- 3) 模拟器实跑 ----------
[ -n "$SIM" ] || fail "模拟器实跑要指定 SIM=<UDID>（或加 --static 只跑前两步）"
mkdir -p "$OUT"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
state=$(xcrun simctl list devices | grep "$SIM" || true)
[ -n "$state" ] || fail "找不到模拟器 $SIM"
if ! grep -q Booted <<<"$state"; then xcrun simctl boot "$SIM"; BOOTED=1; fi
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcodebuild -project YinDuo.xcodeproj -scheme YinDuo -sdk iphonesimulator -destination "id=$SIM" -derivedDataPath build/sim \
  build CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES ARCHS=arm64 2>&1 | grep -E "error:|BUILD (SUCC|FAIL)" | sort -u
xcrun simctl install "$SIM" build/sim/Build/Products/Debug-iphonesimulator/YinDuo.app
dns-sd -B _yinduo-login._tcp local. > "$TMP/browse.txt" 2>&1 & BROWSE=$!; disown $BROWSE
SIMCTL_CHILD_YD_LAN=1 xcrun simctl launch --terminate-running-process "$SIM" me.rrmm.yinduo >/dev/null
for _ in $(seq 1 30); do grep -q ' Add .*_yinduo-login._tcp' "$TMP/browse.txt" && grep -q '音多-' "$TMP/browse.txt" && break; sleep 1; done
kill "$BROWSE" 2>/dev/null || true; BROWSE=""
cat "$TMP/browse.txt" | grep -E 'Add|Rmv' || true
NAME=$(grep ' Add ' "$TMP/browse.txt" | grep '音多-' | tail -1 | sed -E 's/.*_yinduo-login\._tcp\. +//')
[ -n "$NAME" ] || fail "dns-sd -B 没发现「音多-…」服务"
ok "dns-sd 发现服务：${NAME}"
dns-sd -L "$NAME" _yinduo-login._tcp local. > "$TMP/lookup.txt" 2>&1 & LOOK=$!; disown $LOOK
for _ in $(seq 1 10); do grep -q 'can be reached at' "$TMP/lookup.txt" && break; sleep 1; done
kill "$LOOK" 2>/dev/null || true
grep -E 'reached at|v=|build=' "$TMP/lookup.txt" || true
PORT=$(grep 'can be reached at' "$TMP/lookup.txt" | head -1 | sed -E 's/.*:([0-9]+) .*/\1/')
[[ "$PORT" =~ ^[0-9]+$ ]] || fail "dns-sd -L 没拿到端口"
grep -q 'v=1' "$TMP/lookup.txt" && grep -q 'build=' "$TMP/lookup.txt" || fail "TXT 记录缺 v=1 / build="
ok "Bonjour 端口 ${PORT}，TXT 有 v=1 和 build"
BASE="http://127.0.0.1:$PORT"

curl -sS --max-time 10 "$BASE/api/info" > "$OUT/info.json"
python3 - "$OUT/info.json" <<'EOF' || fail "/api/info 形状不对"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["app"] == "音多" and d["build"].isdigit() and d["device"], d
assert [p["id"] for p in d["platforms"]] == ["qishui", "netease", "qq", "kugou", "bodian"], d
assert all(set(p) == {"id", "name", "loggedIn", "nickname"} for p in d["platforms"]), d
print("  info:", json.dumps({k: d[k] for k in ("app", "build", "device")}, ensure_ascii=False),
      "|", " ".join(f'{p["name"]}={"✓"+(p["nickname"] or "") if p["loggedIn"] else "未登录"}' for p in d["platforms"]))
EOF
ok "/api/info"

check_qr() {   # platform channel
  local p=$1 c=${2:-} f="$OUT/qr-$1${2:+-$2}.json"
  curl -sS --max-time 40 -X POST -H 'Content-Type: application/json' \
    -d "{\"platform\":\"$p\"${c:+,\"channel\":\"$c\"}}" "$BASE/api/qr" > "$f"
  python3 - "$f" "$p" "$c" "$BASE" "$OUT" <<'EOF' || fail "/api/qr $p $c 不对：$(head -c 300 "$f")"
import base64, json, sys, time, urllib.parse, urllib.request
f, p, c, base, out = sys.argv[1:6]
d = json.load(open(f))
assert set(d) == {"token", "payload", "image", "expiresAt"}, d
assert d["token"] and (d["payload"] is None) != (d["image"] is None), "payload / image 必须二选一"
assert d["expiresAt"] > time.time(), "expiresAt 应是未来的秒级时间戳"
if d["image"]:
    png = base64.b64decode(d["image"])
    assert png.startswith(b"\x89PNG\r\n\x1a\n"), "image 不是 PNG"
    open(f"{out}/qr-{p}{'-'+c if c else ''}.png", "wb").write(png)
    what = f"image PNG {len(png)}B"
else:
    assert d["payload"].startswith("http"), d["payload"]
    what = "payload " + d["payload"][:60] + "…"
q = urllib.parse.urlencode({"platform": p, "token": d["token"]})
r = json.load(urllib.request.urlopen(f"{base}/api/qr/poll?{q}", timeout=30))
assert set(r) == {"state", "nickname", "message"}, r
assert r["state"] in ("waiting", "scanned"), f"刚出的码轮询应是 waiting：{r}"
q2 = urllib.parse.urlencode({"platform": p, "token": "bogus"})
r2 = json.load(urllib.request.urlopen(f"{base}/api/qr/poll?{q2}", timeout=10))
assert r2["state"] == "expired", r2
print(f"  {p}{'/'+c if c else ''}: {what} · 过期于 {int(d['expiresAt'] - time.time())}s 后 · poll={r['state']}")
EOF
}
for p in qishui netease kugou bodian; do check_qr $p; done
for c in qq wechat qqmusic; do check_qr qq $c; done
ok "/api/qr + /api/qr/poll：汽水、网易云、酷狗、波点、QQ×3 渠道全部匿名出码，轮询 waiting"

# 接口边界：坏平台 400、未知路径 404、方法不对 405、预检 204
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@"; }
[ "$(code -X POST -d '{"platform":"spotify"}' "$BASE/api/qr")" = 400 ] || fail "坏平台应 400"
[ "$(code -X POST -d '{"platform":"qq","channel":"phone"}' "$BASE/api/qr")" = 400 ] || fail "QQ 坏渠道应 400"
[ "$(code "$BASE/nope")" = 404 ] || fail "未知路径应 404"
[ "$(code -X POST "$BASE/api/info")" = 405 ] || fail "方法不对应 405"
[ "$(code -X OPTIONS "$BASE/api/qr")" = 204 ] || fail "预检应 204"
[ "$(curl -s -D - -o /dev/null "$BASE/api/info" | grep -ci 'access-control-allow-origin: \*')" = 1 ] || fail "缺 CORS 头"
ok "错误码与跨域头"

sleep 2
xcrun simctl io "$SIM" screenshot --display=1 "$OUT/page.png" >/dev/null 2>&1 || xcrun simctl io "$SIM" screenshot "$OUT/page.png" >/dev/null
echo "  截图：${OUT}/page.png"
# 关页面 = 停服务：终止 App 后端口应不再应答
xcrun simctl terminate "$SIM" me.rrmm.yinduo >/dev/null 2>&1 || true
sleep 1
[ "$(code "$BASE/api/info" || true)" = 000 ] || fail "App 退出后服务还在"
ok "App 退出后服务已停"
echo "局域网登录：$n 组检查通过"
