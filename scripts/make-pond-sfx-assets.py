#!/usr/bin/env python3
"""把 Freesound CC0 原始素材（加第一版程序合成）处理成 App/Resources/Sounds/*.caf（44.1k 单声道 16bit）。

水声设置里每个槽位的全部候选声音都在这里生成（选项表和 App/PondSFXCore.swift 的 PondSFXCatalog 一一对应，id 同名）：
  入水 pond_splash_<id>_<hi|mid|lo|xl>   id = synth / a1..a6   （字越大越低：+2 / 0 / -2 / -4 半音；synth 直接按字号合成四档）
  点水 pond_touch_<id>_<a|b|c>           id = synth / b1..b6   （0 / +1.5 / -1.5 半音）
  吃字 pond_eat_<id>_<a|b>               id = blip（合成轻啵）/ synth,a1..a6（跟随入水：该入水声 +5/+7 半音、截短 ≤0.45s）；
                                              选 B1..B6 时直接播 pond_touch_b*，不另出文件
  划水 pond_swish_<id>                   id = synth / e1..e8   （3 秒无缝循环，-24 LUFS；短素材 ping-pong 拼长）
  底声 pond_amb_<id>                     id = c（颂钵）/ d（小溪）  （20 秒无缝循环，-22 LUFS）

处理：去首尾静音 → 尾部余弦淡出 → 变调 → 响度统一（入水/点水 -20 LUFS，吃字 -22，划水垫底 -24，峰值 ≤ -1.5 dBFS）。
用法：scripts/make-pond-sfx-assets.py --src <素材目录>
合成选项需要先编译 scripts/pond-sfx-synth.swift 导出原始采样（脚本会自己编译运行）。
"""
import argparse, os, subprocess, sys, tempfile
import numpy as np

SR = 44100
ap = argparse.ArgumentParser()
ap.add_argument("--src", required=True, help="Freesound 原始素材目录（见 App/Resources/Sounds/CREDITS.txt）")
ap.add_argument("--out", default=os.path.join(os.path.dirname(__file__), "..", "App", "Resources", "Sounds"))
ap.add_argument("--only", default="", help="只生成名字里含这段的（调试用）")
args = ap.parse_args()
os.makedirs(args.out, exist_ok=True)


def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32).copy()


def lufs(x):
    # ebur128 用 400ms 窗口，短音效要补零到 ≥1s 才测得出（静音块被绝对门限剔除，不影响结果）
    if len(x) < SR:
        x = np.concatenate([x, np.zeros(SR - len(x), np.float32)])
    with tempfile.NamedTemporaryFile(suffix=".wav") as t:
        write_wav(t.name, x)
        r = subprocess.run(["ffmpeg", "-nostats", "-i", t.name, "-af", "ebur128", "-f", "null", "-"], capture_output=True, text=True).stderr
    tail = r.split("Summary:")[-1]
    for line in tail.splitlines():
        if line.strip().startswith("I:"):
            return float(line.split()[1])
    raise RuntimeError("no lufs")


def write_wav(path, x):
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(SR), "-ac", "1", "-i", "-", "-c:a", "pcm_s16le", path],
                   input=np.clip(x, -1, 1).astype(np.float32).tobytes(), check=True)


def write_caf(path, x):
    with tempfile.NamedTemporaryFile(suffix=".wav") as t:
        write_wav(t.name, x)
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16@44100", "-c", "1", t.name, path], check=True)


def pitch(x, st):
    """变速变调（像放慢/加快磁带）：低 = 更长更闷，高 = 更短更亮。"""
    if st == 0:
        return x.copy()
    r = 2 ** (st / 12)
    n = int(len(x) / r)
    return np.interp(np.arange(n) * r, np.arange(len(x)), x).astype(np.float32)


def trim(x, head_db=-40, tail_db=-56, tail_fade=0.14, max_len=None):
    pk = np.abs(x).max()
    a = np.argmax(np.abs(x) > pk * 10 ** (head_db / 20))
    # 尾部：包络（5ms RMS）掉到峰值 tail_db 以下
    h = int(0.005 * SR)
    env = np.sqrt(np.convolve(x ** 2, np.ones(h) / h, "same"))
    idx = np.where(env > pk * 10 ** (tail_db / 20))[0]
    b = idx[-1] if len(idx) else len(x)
    a = max(0, a - int(0.004 * SR))
    y = x[a:b].copy()
    if max_len:
        y = y[: int(max_len * SR)]
    f = min(int(tail_fade * SR), len(y) // 2)
    y[-f:] *= 0.5 * (1 + np.cos(np.linspace(0, np.pi, f)))
    k = int(0.003 * SR)
    y[:k] *= np.linspace(0, 1, k)
    return y


def normalize(x, target, ceiling_db=-1.5):
    """增益到目标响度；短促音效峰值高、响度上不去，用 tanh 软限幅把尖峰压下来再补增益（最多 8 轮）。"""
    lim = 10 ** (ceiling_db / 20)
    y = x
    for _ in range(8):
        g = 10 ** ((target - lufs(y)) / 20)
        y = np.tanh(y * g / lim * 0.9) * lim / np.tanh(0.9) if np.abs(y * g).max() > lim else y * g
        if abs(lufs(y) - target) < 0.3:
            break
    y = y * min(1.0, lim / np.abs(y).max())
    return y, lufs(y), 20 * np.log10(np.abs(y).max()), False




def emit(name, x, target):
    if args.only and args.only not in name:
        return
    y, l, pk, capped = normalize(x, target)
    path = os.path.join(args.out, name + ".caf")
    write_caf(path, y)
    print(f"{name:26s} {len(y)/SR:5.2f}s  {l:6.1f} LUFS  peak {pk:5.1f} dBFS{'  (峰值封顶)' if capped else ''}")


# ---------------- 素材表 ----------------
SPLASH = {"a1": "682165_3", "a2": "682165_2", "a3": "443380_0", "a4": "443380_2", "a5": "234528_w", "a6": "386429_w"}
TOUCH = {"b1": "273870_w", "b2": "257349_0", "b3": "257349_2", "b4": "96125_w", "b5": "395556_1", "b6": "470082_2"}
SWISH = {"e1": "154648", "e2": "86225", "e3": "321489", "e4": "316598", "e5": "783806", "e6": "431627", "e7": "461219", "e8": "842166"}
AMB = {"c": "573805", "d": "727070"}


def clip(name):
    return load(f"{args.src}/c2/{name}.wav")


# ---------------- 合成（第一版 a92f714 的程序合成）----------------
synth_dir = tempfile.mkdtemp(prefix="pondsynth.")
exe = os.path.join(synth_dir, "exp")
subprocess.run(["swiftc", "-O", "-o", exe, os.path.join(os.path.dirname(__file__), "pond-sfx-synth.swift")], check=True, capture_output=True)
subprocess.run([exe, synth_dir], check=True, capture_output=True)


def synth(name):
    return np.fromfile(os.path.join(synth_dir, name + ".f32"), np.float32)


# ---------------- 入水 / 吃字 ----------------
TIERS = [("hi", 2), ("mid", 0), ("lo", -2), ("xl", -4)]
for key, srcname in [("synth", None)] + list(SPLASH.items()):
    if key == "synth":
        tiers = {t: trim(synth("splash_" + t)) for t, _ in TIERS}
        base = tiers["mid"]
    else:
        drop = trim(clip(srcname), max_len=0.9)
        tiers = {t: trim(pitch(drop, st), max_len=0.9) for t, st in TIERS}
        base = drop
    for t, _ in TIERS:
        emit(f"pond_splash_{key}_{t}", tiers[t], -20)
    # 跟随入水：同一个声音 +5 / +7 半音、截短
    for name, st in [("a", 5), ("b", 7)]:
        emit(f"pond_eat_{key}_{name}", trim(pitch(base, st), max_len=0.45, tail_fade=0.12), -22)
# 合成·轻啵
for name in ["a", "b"]:
    emit(f"pond_eat_blip_{name}", trim(synth("eat_" + name), tail_fade=0.05), -22)

# ---------------- 点水 ----------------
for key, srcname in [("synth", None)] + list(TOUCH.items()):
    if key == "synth":
        vs = {n: trim(synth("touch_" + n)) for n in "abc"}
    else:
        tap = trim(clip(srcname), max_len=0.9)
        vs = {n: trim(pitch(tap, st), max_len=0.9) for n, st in [("a", 0), ("b", 1.5), ("c", -1.5)]}
    for n, x in vs.items():
        emit(f"pond_touch_{key}_{n}", x, -20)


# ---------------- 循环 ----------------
def highpass(x, f=90):
    with tempfile.NamedTemporaryFile(suffix=".wav") as t:
        write_wav(t.name, x)
        return np.frombuffer(subprocess.run(["ffmpeg", "-v", "error", "-i", t.name, "-af", f"highpass=f={f}", "-f", "f32le", "-"],
                                            capture_output=True, check=True).stdout, np.float32).copy()


def pingpong(x, need):
    """短素材拼长：正放 + 倒放交替（转折点样本相同，无跳变），拼到 ≥ need 个采样。"""
    unit = np.concatenate([x, x[::-1]])
    out = unit
    while len(out) < need:
        out = np.concatenate([out, unit])
    return out


def make_loop(src, L, X, label):
    """在素材里找电平最平稳的一段（长 L+X），首尾 X 秒等功率交叉淡化 → 无缝循环（长 L）。"""
    short = len(src) < (L + X + 2.5) * SR
    if short:
        src = pingpong(src, int((L + X + 2.5) * SR))
    L, X = int(L * SR), int(X * SR)
    hop = int(0.1 * SR)
    frames = np.array([np.sqrt((src[i:i + hop] ** 2).mean()) + 1e-9 for i in range(0, len(src) - hop, hop)])
    db = 20 * np.log10(frames)
    need = (L + X) // hop
    best, best_i = 1e9, 0
    for i in range(0, len(db) - need):
        w = db[i:i + need]
        # 平稳 = 逐帧电平标准差小；同时要比整段底噪明显（挑掉静音段）、不能有突起
        score = w.std() + 0.5 * (w.max() - np.median(w)) - 0.15 * (w.mean() - np.percentile(db, 10))
        if score < best:
            best, best_i = score, i
    start = best_i * hop
    seg = src[start:start + L + X].copy()
    out = seg[:L].copy()
    t = np.linspace(0, np.pi / 2, X)
    out[:X] = out[:X] * np.sin(t) + seg[L:L + X] * np.cos(t)
    print(f"  {label}: 取 {start/SR:.1f}s 起 {L/SR:.0f}s（平稳度分 {best:.2f}{'，素材太短 ping-pong 拼长' if short else ''}；片段电平 {db[best_i:best_i+need].mean():.1f} dB，整段中位 {np.median(db):.1f} dB）")
    return out


# 划水：3 秒
for key, sid in [("synth", None)] + list(SWISH.items()):
    if args.only and args.only not in f"pond_swish_{key}":
        continue
    if key == "synth":
        src = synth("stream")
        L, X = int(3.0 * SR), int(0.4 * SR)
        seg = src[:L + X].copy(); out = seg[:L].copy()
        t = np.linspace(0, np.pi / 2, X)
        out[:X] = out[:X] * np.sin(t) + seg[L:L + X] * np.cos(t)
    else:
        src = highpass(load(f"{args.src}/{sid}.mp3"))
        out = make_loop(src, 3.0, 0.4, f"划水 {key} {sid}")
    emit(f"pond_swish_{key}", out, -24)

# 环境底声：20 秒
for key, sid in AMB.items():
    if args.only and args.only not in f"pond_amb_{key}":
        continue
    src = highpass(load(f"{args.src}/{sid}.mp3"), 40)
    out = make_loop(src, 20.0, 2.0, f"底声 {key} {sid}")
    emit(f"pond_amb_{key}", out, -22)
