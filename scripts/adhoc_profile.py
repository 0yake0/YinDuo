#!/usr/bin/env python3
"""给 YinDuo 建 bundle id + Ad Hoc 描述文件（带全部已登记设备）。

用法：TF_INTERNAL_DIR=<含 tf_internal.py 的目录> python3 scripts/adhoc_profile.py
tf_internal.api(method, path, body=None) 是 App Store Connect API 的封装（JWT 凭据由它自己从本机读取，不入库）。
"""
import base64, os, re, subprocess, sys

_tf_dir = os.environ.get("TF_INTERNAL_DIR")
if not _tf_dir:
    sys.exit("需要 TF_INTERNAL_DIR=<含 tf_internal.py 的目录>（App Store Connect API 封装）")
sys.path.insert(0, os.path.expanduser(_tf_dir))
from tf_internal import api  # noqa: E402

BUNDLE = "me.rrmm.yinduo"
NAME = "YinDuo-AdHoc"
OUT = os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")


def keychain_serial():
    pem = subprocess.run(["security", "find-certificate", "-c", "Apple Distribution", "-p"],
                         capture_output=True, text=True).stdout
    out = subprocess.run(["openssl", "x509", "-noout", "-serial"], input=pem, capture_output=True, text=True).stdout
    m = re.search(r"serial=([0-9A-F]+)", out)
    return m.group(1).lstrip("0") if m else None


def main():
    serial = keychain_serial()
    cert = next(c["id"] for c in api("GET", "/v1/certificates?limit=200")["data"]
                if c["attributes"]["certificateType"] == "DISTRIBUTION"
                and c["attributes"]["serialNumber"].lstrip("0").upper() == serial)
    found = [x for x in api("GET", f"/v1/bundleIds?filter[identifier]={BUNDLE}")["data"]
             if x["attributes"]["identifier"] == BUNDLE]
    if found:
        bid = found[0]["id"]
    else:
        r = api("POST", "/v1/bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": BUNDLE, "name": "YinDuo", "platform": "IOS"}}})
        bid = r["data"]["id"]
    devs = [x["id"] for x in api("GET", "/v1/devices?filter[platform]=IOS&filter[status]=ENABLED&limit=200")["data"]]
    for p in api("GET", f"/v1/profiles?filter[name]={NAME}&limit=50").get("data", []):
        api("DELETE", f"/v1/profiles/{p['id']}")
    rel = {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
           "certificates": {"data": [{"type": "certificates", "id": cert}]},
           "devices": {"data": [{"type": "devices", "id": d} for d in devs]}}
    r = api("POST", "/v1/profiles", {"data": {"type": "profiles",
                                              "attributes": {"name": NAME, "profileType": "IOS_APP_ADHOC"},
                                              "relationships": rel}})
    if "data" not in r:
        sys.exit(f"建描述文件失败：{r}")
    a = r["data"]["attributes"]
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, a["uuid"] + ".mobileprovision"), "wb") as f:
        f.write(base64.b64decode(a["profileContent"]))
    print(f"✅ {NAME} 设备 {len(devs)} 台 到期 {a['expirationDate'][:10]}")


if __name__ == "__main__":
    main()
