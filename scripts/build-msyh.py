#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
build-msyh.py —— 把中文字体打包成可替换「微软雅黑全家桶」的 TTC 六件套

解决的三个真实坑：
  1. cmap 缺 (3,10) UCS-4 子表
     Win11 shell 查 BMP 外码位会沿回退链反复重试，导致开始菜单/资源管理器卡。
     HarmonyOS Sans SC 原版只有 0/3 + 3/1，本脚本自动合成 (3,10)。
  2. unitsPerEm 不一致（雅黑 2048 / 很多新字体 1000）
    度量按比例换算，否则行高错乱。--metrics-from 指定参照。
  3. name table 布局必须复刻原版
     原版：nameID1 = "Microsoft YaHei" + 字重词，nameID2 恒为 "Regular"，
           nameID16 = "Microsoft YaHei"，nameID17 = 字重词。
     弄错会让 Windows 认不出 Bold/Light 变体。

槽位（与 C:\\Windows\\Fonts 下的真实文件名一一对应）：
  msyh.ttc    Regular    400
  msyhbd.ttc  Bold       700
  msyhl.ttc   Light      300
  msyhsb.ttc  Semibold   600
  msyhsl.ttc  Semilight  350
  msyhhv.ttc  Heavy      900

用法：
  python build-msyh.py --metrics-from <原版 msyh.ttc> --out D:\\font-build \
      --regular Reg.ttf --bold Bold.ttf --light Light.ttf \
      --semibold Medium.ttf --semilight Light.ttf --heavy Black.ttf
"""
import argparse
import os

from fontTools.ttLib import TTFont, TTCollection
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable
from fontTools.varLib.instancer import instantiateVariableFont

CN_BASE = "微软雅黑"

# (输出文件, face0 族名是否带 UI, 字重词, PostScript 词干, 声明字重)
SLOTS = [
    ("msyh.ttc",   "Regular",   "MicrosoftYaHei",            400),
    ("msyhbd.ttc", "Bold",      "MicrosoftYaHei-Bold",       700),
    ("msyhl.ttc",  "Light",     "MicrosoftYaHei-Light",      300),
    ("msyhsb.ttc", "Semibold",  "MicrosoftYaHei-Semibold",   600),
    ("msyhsl.ttc", "Semilight", "MicrosoftYaHeiSemilight",   350),
    ("msyhhv.ttc", "Heavy",     "MicrosoftYaHei-Heavy",      900),
]


def load_at_weight(source, weight):
    font = TTFont(source, fontNumber=0, lazy=False)
    if "fvar" not in font:
        return font
    axes = {a.axisTag: (a.minValue, a.defaultValue, a.maxValue) for a in font["fvar"].axes}
    if "wght" not in axes:
        raise SystemExit("  变量字体没有 wght 轴")
    lo, df, hi = axes["wght"]
    target = min(max(weight, lo), hi)
    return font if abs(target - df) < 1e-6 else instantiateVariableFont(font, {"wght": target}, inplace=False)


def ensure_ucs4(font):
    """缺 (3,10) 就用 BMP 映射合成一张 format 4 子表。"""
    cm = font["cmap"]
    if any(t.platformID == 3 and t.platEncID == 10 for t in cm.tables):
        return False
    bmp = {}
    for t in cm.tables:
        if t.isUnicode():
            for cp, g in t.cmap.items():
                if cp <= 0xFFFF:
                    bmp.setdefault(cp, g)
    if not bmp:
        bmp = {cp: g for cp, g in (cm.getBestCmap() or {}).items() if cp <= 0xFFFF}
    new = CmapSubtable.newSubtable(4)
    new.platformID, new.platEncID, new.language = 3, 10, 0
    new.cmap = bmp
    cm.tables.append(new)
    return True


def apply_metrics(font, ref_path):
    ref = TTFont(ref_path, fontNumber=0, lazy=False)
    r_upm, t_upm = ref["head"].unitsPerEm, font["head"].unitsPerEm
    s = t_upm / r_upm
    rh, ro = ref["hhea"], ref["OS/2"]
    sc = lambda v: int(round(v * s))

    font["hhea"].ascender = sc(rh.ascender)
    font["hhea"].descender = sc(rh.descender)
    font["hhea"].lineGap = sc(rh.lineGap)

    o = font["OS/2"]
    o.sTypoAscender = sc(ro.sTypoAscender)
    o.sTypoDescender = sc(ro.sTypoDescender)
    o.sTypoLineGap = sc(ro.sTypoLineGap)
    o.usWinAscent = max(int(o.usWinAscent), sc(ro.usWinAscent))
    o.usWinDescent = max(int(o.usWinDescent), sc(ro.usWinDescent))
    if hasattr(ro, "sxHeight"):
        o.sxHeight = sc(ro.sxHeight)
    if hasattr(ro, "sCapHeight"):
        o.sCapHeight = sc(ro.sCapHeight)
    return r_upm, t_upm, s


def set_names(font, family, base, sub, ps):
    """复刻原版 nameID 布局：1=带字重词的族名, 2=Regular, 16=基础族名, 17=字重词。"""
    name = font["name"]
    combos = {(r.platformID, r.platEncID, r.langID) for r in name.names}
    if not combos:
        combos = {(3, 1, 0x409), (1, 0, 0)}

    for pid, eid, lid in combos:
        is_cn = pid == 3 and lid in (0x0804, 0x0404, 0x1004)
        cn_suffix = "" if sub == "Regular" else f" {sub}"
        fam = (CN_BASE + cn_suffix) if is_cn else family
        base_v = (CN_BASE if sub == "Regular" else CN_BASE) if is_cn else base
        name.setName(fam, 1, pid, eid, lid)
        name.setName("Regular", 2, pid, eid, lid)
        name.setName(fam, 3, pid, eid, lid)
        name.setName(fam, 4, pid, eid, lid)
        name.setName(ps, 6, pid, eid, lid)
        name.setName(base_v, 16, pid, eid, lid)
        name.setName(sub, 17, pid, eid, lid)


def fix_weight(font, weight):
    o = font["OS/2"]
    o.usWeightClass = weight
    if weight >= 600:
        o.fsSelection = (o.fsSelection & ~0x40) | 0x20
        font["head"].macStyle |= 0x01
    else:
        o.fsSelection = (o.fsSelection & ~0x20) | 0x40
        font["head"].macStyle &= ~0x01


def build_slot(source, weight, out_path, sub, ps0, metrics_from):
    faces, notes = [], []
    for idx, ui in enumerate((False, True)):
        f = load_at_weight(source, weight)
        added = ensure_ucs4(f)
        base = "Microsoft YaHei UI" if ui else "Microsoft YaHei"
        family = base if sub == "Regular" else f"{base} {sub}"
        ps = ps0 + ("UI" if ui else "")
        if ui:
            ps = ps0.replace("MicrosoftYaHei", "MicrosoftYaHeiUI")
        set_names(f, family, base, sub, ps)
        fix_weight(f, weight)
        mtxt = ""
        if metrics_from:
            r, t, s = apply_metrics(f, metrics_from)
            mtxt = f" 度量 {r}->{t} x{s:.4f}"
        subs = sorted({f"{t.platformID}/{t.platEncID}" for t in f["cmap"].tables})
        ok = any(t.platformID == 3 and t.platEncID == 10 for t in f["cmap"].tables)
        notes.append(f"    face#{idx} {family:<34} glyphs={f['maxp'].numGlyphs:<6} "
                     f"cmap={','.join(subs):<16} UCS4={'OK' if ok else '缺!'}"
                     f"{' (已合成)' if added else ''}{mtxt}")
        faces.append(f)
    coll = TTCollection()
    coll.fonts = faces
    coll.save(out_path)
    return notes, os.path.getsize(out_path) / 1048576


def main():
    ap = argparse.ArgumentParser()
    for slot in ("regular", "bold", "light", "semibold", "semilight", "heavy"):
        ap.add_argument(f"--{slot}", help=f"{slot} 字重的源字体")
    ap.add_argument("--metrics-from", help="度量参照（原版 msyh.ttc）")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    src_map = {
        "Regular": a.regular, "Bold": a.bold, "Light": a.light,
        "Semibold": a.semibold, "Semilight": a.semilight, "Heavy": a.heavy,
    }
    if not a.regular:
        raise SystemExit("至少要给 --regular")
    # 缺的槽位回退到 regular
    for k, v in list(src_map.items()):
        if not v:
            src_map[k] = a.regular
    if a.metrics_from and not os.path.exists(a.metrics_from):
        raise SystemExit(f"metrics 参照不存在: {a.metrics_from}")
    os.makedirs(a.out, exist_ok=True)

    print(f"{'文件':<12}{'字重':<11}{'大小':>8}   源文件")
    print("-" * 78)
    for fname, sub, ps0, weight in SLOTS:
        src = src_map[sub]
        if not os.path.exists(src):
            print(f"{fname:<12}{sub:<11}   跳过（源不存在：{src}）")
            continue
        notes, mb = build_slot(src, weight, os.path.join(a.out, fname), sub, ps0, a.metrics_from)
        print(f"{fname:<12}{sub:<11}{mb:>7.2f}MB   {os.path.basename(src)}")
        for n in notes:
            print(n)
    print(f"\n输出目录：{a.out}")


if __name__ == "__main__":
    main()
