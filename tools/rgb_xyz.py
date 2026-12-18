"""Build RAM-only CobLux color calibration commands from measured primary xyY."""

import argparse
import csv
import math
from pathlib import Path


# Linear sRGB to D65 XYZ, W3C CSS Color 4, sample color conversion code.
SRGB = ((506752 / 1228815, 87881 / 245763, 12673 / 70218),
        (87098 / 409605, 175762 / 245763, 12673 / 175545),
        (7918 / 409605, 87881 / 737289, 1001167 / 1053270))
SCALE = 1_000_000
EN_MAX = 1376


def matrix(primaries):
    """Solve [Xr Xg Xb; Yr Yg Yb; Zr Zg Zb] * M = sRGB_to_XYZ."""
    if set(primaries) != set("RGB"):
        raise ValueError("每档需要 R、G、B 各一次测量")
    rows = [list(row) + list(ref) for row, ref in zip(
        zip(*(primaries[c] for c in "RGB")), SRGB)]
    scale = max(max(row[:3]) for row in rows)
    for i in range(3):
        pivot = max(range(i, 3), key=lambda k: abs(rows[k][i]))
        rows[i], rows[pivot] = rows[pivot], rows[i]
        if abs(rows[i][i]) <= scale * 1e-7:
            raise ValueError("三原色数据接近共线，请核对测量")
        rows[i] = [v / rows[i][i] for v in rows[i]]
        for j in range(3):
            if i != j:
                rows[j] = [v - rows[j][i] * u for v, u in zip(rows[j], rows[i])]
    white = [sum(row[3:]) for row in rows]
    if min(white) <= 0:
        raise ValueError("D65 白点超出可用色域，请核对三原色和暗场读数")
    coeff = [round(v * SCALE / sum(white)) for row in rows for v in row[3:]]
    if max(map(abs, coeff)) > 4 * SCALE or any(sum(coeff[i:i+3]) <= 0 for i in (0, 3, 6)):
        raise ValueError("矩阵超过固件范围，请核对测量值")
    return coeff


def commands(rows):
    levels = {}
    for row in rows:
        en, channel = int(row["en"]), row["channel"].strip().upper()
        x, y, lum = (float(row[k]) for k in ("x", "y", "Y"))
        if not (0 < en <= EN_MAX and channel in ("R", "G", "B") and
                0 < x < 1 and 0 < y < 1 and x + y <= 1 and 0 < lum < math.inf):
            raise ValueError(f"EN {en} 的通道、色坐标或 Y 不合法")
        group = levels.setdefault(en, {})
        if channel in group:
            raise ValueError(f"EN {en} 的 {channel} 重复")
        group[channel] = (x * lum / y, lum, (1 - x - y) * lum / y)
    if not 2 <= len(levels) <= 12:
        raise ValueError("请提供 2 至 12 档实测 EN")
    lines = ["rgb_cal restore", "rgb_cal freq 31250", f"rgb_cal xyz_begin {EN_MAX}"]
    for en in sorted(levels):
        lines.append(" ".join(map(str, ["rgb_cal", "xyz_point", en, *matrix(levels[en])])))
    return lines + ["rgb_cal xyz_apply", "rgb_cal status"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    args = parser.parse_args()
    with args.csv.open(encoding="utf-8-sig", newline="") as stream:
        try:
            print("\n".join(commands(csv.DictReader(stream))))
        except (ValueError, KeyError, TypeError, OverflowError) as error:
            parser.error(f"标定表无效，请核对 en,channel,x,y,Y 五列。{error}")
