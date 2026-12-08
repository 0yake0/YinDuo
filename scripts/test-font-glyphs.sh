#!/bin/bash
# 内置字体不得有内外轮廓同向（同向会被非零填充规则涂成实心方块，如「回」）
set -e
cd "$(dirname "$0")/.."
python3 - <<'P'
import sys, glob, importlib.util
from fontTools.ttLib import TTFont
from fontTools.pens.recordingPen import RecordingPen
from fontTools.pens.areaPen import AreaPen
bad = []
for f in glob.glob("App/Fonts/*.ttf"):
    t = TTFont(f); gs = t.getGlyphSet(); cm = t.getBestCmap()
    for ch in "回日口国画鱼吃利丽兴圃":
        n = cm.get(ord(ch))
        if not n: continue
        rp = RecordingPen(); gs[n].draw(rp)
        cs = []; cur = []
        for op, a in rp.value:
            cur.append((op, a))
            if op in ("closePath", "endPath"): cs.append(cur); cur = []
        areas = []
        for c in cs:
            ap = AreaPen(gs)
            from fontTools.pens.recordingPen import replayRecording
            replayRecording(c, ap); areas.append(ap.value)
        if len(areas) > 1 and all(a < 0 for a in areas) and ch in "回口日":
            bad.append(f"{f.split('/')[-1]}:{ch}")
# 「回」的小口在原字体里就没挖孔（只有 3 个轮廓），补孔后应 ≥4
for f in glob.glob("App/Fonts/ZCOOL*.ttf"):
    t = TTFont(f); n = t.getBestCmap()[ord("回")]
    if t["glyf"][n].numberOfContours < 4: bad.append(f"{f.split('/')[-1]}:回缺内孔")
print("同向轮廓:", bad or "无")
sys.exit(1 if bad else 0)
P
