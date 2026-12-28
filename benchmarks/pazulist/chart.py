#!/usr/bin/env python3
"""Render ranked perf symbols + subsystem groups from pazulist perf reports.

Usage: chart.py <functions.txt> <out.svg> [functions4205.txt]
Prints the grouped table to stdout (for the README / report).
"""
import re
import sys
import xml.sax.saxutils as sax

def classify(sym: str) -> str:
    s = sym
    if any(k in s for k in ("layoutRegion", "layoutChildren", "refreshGrid",
                            "solveLine", "distributePrecisely", "placeBoxes",
                            "layouts::place", "layouts::widgetBounds",
                            "drawQueue::place", "takePlacements")):
        return "Layout solver + placement"
    if any(k in s for k in ("refreshSubtree", "registerInterests", "byDepth")):
        return "Region refresh / traversal"
    if any(k in s for k in ("runtime::update", "finishRun", "stepScrolls",
                            "clipFor", "enterRegion", "leaveRegion")):
        return "Runtime frame orchestration"
    if any(k in s for k in ("tables::", "hashes::", "widgetIds::", "sets::")):
        return "Hash tables + WidgetId"
    if any(k in s for k in ("rawAlloc", "rawDealloc", "eqcopy_", "eqdup_",
                            "setLen", "markGray", "newSeq", "system.add")):
        return "Alloc / copy / GC"
    if s.startswith("drawQueue::"):
        return "Draw queue"
    if "font" in s or "textWidth" in s or "placement" in s:
        return "Text / font"
    if "[unknown]" in s or "[k]" in s:
        return "Kernel / unknown"
    return "Other"

def parse(path):
    rows = []
    for line in open(path, errors="replace"):
        m = re.match(r"\s*([\d.]+)%\s+\S+\s+\S+\s+\[\.\]\s+(.*\S)\s*$", line)
        if m:
            rows.append((float(m.group(1)), m.group(2).strip()))
    return rows

def groups(rows):
    g = {}
    for pct, sym in rows:
        g[classify(sym)] = g.get(classify(sym), 0.0) + pct
    return sorted(g.items(), key=lambda kv: -kv[1])

def short(sym):
    sym = sym.split("(")[0]
    return sym

def bar_panel(title, items, x0, y0, width=170, row_h=24, maxv=None):
    out = [f'<text x="{x0}" y="{y0-8}" class="h">{sax.escape(title)}</text>']
    maxv = maxv or max(v for _, v in items)
    y = y0
    for label, v in items:
        bw = max(2.0, width * v / maxv)
        out.append(f'<text x="{x0}" y="{y+15}" class="t">{sax.escape(label)}</text>')
        out.append(f'<rect x="{x0+300}" y="{y+3}" width="{bw:.1f}" height="13" class="b"/>')
        out.append(f'<text x="{x0+306+bw:.0f}" y="{y+15}" class="v">{v:.2f}%</text>')
        y += row_h
    return out, y

def main():
    src, out_path = sys.argv[1], sys.argv[2]
    rows = parse(src)
    grp = groups(rows)
    print("== subsystem groups (10000 rows) ==")
    for name, pct in grp:
        print(f"{pct:6.2f}%  {name}")
    print("== top symbols ==")
    for pct, sym in rows[:20]:
        print(f"{pct:6.2f}%  {short(sym)}")
    top = [(short(s), p) for p, s in rows[:15]]
    panel1, y1 = bar_panel("Top symbols — plain 10000 rows (% of cycles)", top, 20, 44)
    panel2, y2 = bar_panel("Subsystems grouped — plain 10000 rows", grp, 560, 44)
    height = max(y1, y2) + 30
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="1080" height="{height}" viewBox="0 0 1080 {height}">',
           '<style>.h{font:600 15px sans-serif;fill:#111}.t{font:12px sans-serif;fill:#222}'
           '.v{font:12px sans-serif;fill:#111}.b{fill:#2f6fb2}.f{font:11px sans-serif;fill:#666}</style>',
           f'<rect width="1080" height="{height}" fill="#fff"/>',
           '<text x="20" y="22" class="h" style="font-size:18px">pazulist — ranked perf (flat, -F 997)</text>']
    svg += panel1 + panel2
    svg.append(f'<text x="20" y="{height-8}" class="f">Expanded column = plain rows, no windowing. Subsystem mapping in chart.py classify().</text>')
    svg.append("</svg>")
    open(out_path, "w").write("\n".join(svg))
    print(f"wrote {out_path}")

if __name__ == "__main__":
    main()