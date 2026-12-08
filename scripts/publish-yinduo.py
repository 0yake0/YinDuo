#!/usr/bin/env python3
"""音多线上配置发布：软件源（版本更新 + 用户数统计）和通知，传到 Cloudflare R2（dl.oneduo.app/yinduo/）。

  python3 scripts/publish-yinduo.py source [--notes "· 改了什么\n· 又改了什么"]   # 按 project.yml 当前版本发软件源
  python3 scripts/publish-yinduo.py notice add --title 标题 --body 正文 [--url 抖音链接] [--action 按钮字] [--silent] [--versions "<0.11.0"]
  python3 scripts/publish-yinduo.py notice list
  python3 scripts/publish-yinduo.py notice remove <id>

App 端（App/Settings/YinDuoServices.swift）：
  · 启动 / 回前台超 30 分钟读 yinduo/yinduo.json（UA = YinDuo-iOS/<版本>）→ 比版本出「有新版」；
    后端 oneduo_usage.py 按这个路径 + UA 数每天独立设备 = 用户数。
  · 读 yinduo/notice.json → 设置「通知」列表 + 红点；popup 不为 false 的新通知进 App 弹一次。
凭据（不入库）：ONEDUO_CF_TOKEN 或 ~/.config/oneduo/cf_token；账号 ONEDUO_CF_ACCOUNT 或 ~/.config/oneduo/cf_account。
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import secrets
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).absolute().parents[1]
CONF = pathlib.Path.home() / ".config/oneduo"
BUCKET = os.environ.get("ONEDUO_R2_BUCKET", "oneduo-dl")
PUBLIC = "https://dl.oneduo.app"
SOURCE_KEY = "yinduo/yinduo.json"
NOTICE_KEY = "yinduo/notice.json"
UA = "YinDuo-publish/1"   # 不以 YinDuo-iOS 开头，免得算进用户数


def cred(env, name):
    v = os.environ.get(env) or ((CONF / name).read_text().strip() if (CONF / name).exists() else "")
    if not v:
        sys.exit(f"缺凭据：{env} 或 {CONF / name}")
    return v


def api():
    return f"https://api.cloudflare.com/client/v4/accounts/{cred('ONEDUO_CF_ACCOUNT', 'cf_account')}/r2/buckets/{BUCKET}/objects/"


def put(key, obj):
    data = json.dumps(obj, ensure_ascii=False, indent=2).encode()
    req = urllib.request.Request(api() + key, data=data, method="PUT", headers={
        "Authorization": "Bearer " + cred("ONEDUO_CF_TOKEN", "cf_token"), "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "public, max-age=60", "User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        if r.status != 200:
            sys.exit(f"上传失败 {key}: HTTP {r.status}")
    # 公网回读校验（带随机参数绕 CDN 缓存）
    back = fetch(key, bust=True)
    if back != obj:
        sys.exit(f"回读不一致：{PUBLIC}/{key}")
    print(f"OK {PUBLIC}/{key}")


def fetch(key, bust=False):
    url = f"{PUBLIC}/{key}" + (f"?t={secrets.token_hex(4)}" if bust else "")
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=30) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def project_version():
    y = (ROOT / "project.yml").read_text()
    v = re.search(r"MARKETING_VERSION:\s*\"?([\d.]+)", y)
    b = re.search(r"CURRENT_PROJECT_VERSION:\s*\"?(\d+)", y)
    if not v:
        sys.exit("project.yml 里找不到 MARKETING_VERSION")
    return v.group(1), (b.group(1) if b else "")


def cmd_source(a):
    ver, build = project_version()
    today = datetime.date.today().isoformat()
    obj = {
        "name": "音多",
        "identifier": "app.oneduo.yinduo",
        "website": "https://oneduo.app/yinduo",
        "apps": [{
            "name": "音多",
            "bundleIdentifier": "me.rrmm.yinduo",
            "developerName": "OneDuo",
            "version": ver,
            "build": build,
            "versionDate": today,
            "versionDescription": a.notes or "",
            "localizedDescription": "音多 — 音乐本无门户。",
            "iconURL": "",
            "downloadURL": a.url or "",
            "pageURL": "https://oneduo.app/yinduo",
        }],
        "news": [],
    }
    put(SOURCE_KEY, obj)


def load_notices():
    return (fetch(NOTICE_KEY, bust=True) or {}).get("notices", [])


def cmd_notice(a):
    items = load_notices()
    if a.op == "list":
        for n in items:
            print(f"{n['id']}  {n.get('date', '')}  {n['title']}  {'(不弹)' if n.get('popup') is False else ''}")
        print(f"共 {len(items)} 条")
        return
    if a.op == "remove":
        left = [n for n in items if n["id"] != a.id]
        if len(left) == len(items):
            sys.exit(f"没有这条：{a.id}")
        items = left
    elif a.op == "add":
        if not a.title or not a.body:
            sys.exit("add 要 --title 和 --body")
        n = {"id": datetime.datetime.now().strftime("%Y%m%d%H%M") + "-" + secrets.token_hex(2),
             "title": a.title, "body": a.body.replace("\\n", "\n"), "date": datetime.date.today().isoformat()}
        if a.url:
            n["url"] = a.url
        if a.action:
            n["action"] = a.action
        if a.silent:
            n["popup"] = False
        if a.versions:
            n["versions"] = a.versions
        items = [n] + items
        print("新增", n["id"])
    put(NOTICE_KEY, {"notices": items[:50]})


def main():
    p = argparse.ArgumentParser(description="音多软件源 / 通知发布")
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("source")
    s.add_argument("--notes", default="")
    s.add_argument("--url", default="")
    n = sub.add_parser("notice")
    n.add_argument("op", choices=["add", "list", "remove", "init"])
    n.add_argument("id", nargs="?")
    n.add_argument("--title")
    n.add_argument("--body")
    n.add_argument("--url")
    n.add_argument("--action")
    n.add_argument("--silent", action="store_true", help="只进列表亮红点，不弹窗")
    n.add_argument("--versions", help='只给某些版本，如 "<0.11.0"')
    a = p.parse_args()
    if a.cmd == "source":
        cmd_source(a)
    elif a.op == "init":
        if fetch(NOTICE_KEY, bust=True) is None:
            put(NOTICE_KEY, {"notices": []})
        else:
            print("notice.json 已存在，不覆盖")
    else:
        cmd_notice(a)


if __name__ == "__main__":
    main()
