#!/usr/bin/env python3
"""生成 README 的 ech 架构图：ech-arch-{light,dark}.svg 和英文版 ech-arch-en-{light,dark}.svg，写在 docs/images/。
文字宽度是估算的，改了文案后在浏览器里看一遍，浅色、深色都看。用法：python3 scripts/ech-arch.py"""
import os, unicodedata
from xml.sax.saxutils import escape

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "images")

THEMES = {
    "light": dict(card="#ffffff", line="#e2e6e7", mid="#f1f8f8", midline="#9fd1d1", ink="#1f2329",
                  ink2="#646a73", acc="#008081", chip="#eef2f2", cmdbg="#ffffff", cmdline="#dde2e3",
                  bubble="#e3f1f1", arrow="#b9c0c2"),
    "dark": dict(card="#1b2021", line="#313a3b", mid="#16292a", midline="#2d6667", ink="#e6eaea",
                 ink2="#9aa4a5", acc="#4ccaca", chip="#283031", cmdbg="#1b2021", cmdline="#364041",
                 bubble="#1c3d3e", arrow="#5b6566"),
}

TEXT = {
    "zh": dict(
        aria="ech 的架构：Claude Code、Codex 用 ech 命令和配套的 skill，只读查询回响备份里各台电脑的会话、提交和版本",
        ai="AI", ask="上次做到哪了？接着做",
        mid="ech 命令 + skill",
        groups=[("找和读", [("find", "搜关键词"), ("segs", "看分段"), ("read", "读原文")]),
                ("接着做", [("context", "接上会话"), ("resume", "恢复命令")]),
                ("写周报", [("list", "会话、提交和版本"), ("--detail", "每段做了什么")]),
                ("整理目录", [("mv", "改名、移动，会话和记忆跟着过去")]),
                ("备份", [("backup", "立即备份"), ("index", "更新索引")])],
        bottom="回响备份（iCloud 云盘）和本机索引",
        chips=["各台电脑的会话", "提交和版本", "回顾和阶段总结"],
        side=["查询只读，不改动会话", "密钥在写入备份前打码"],
    ),
    "en": dict(
        aria="How ech works: Claude Code and Codex use the ech command and its skill to query, read-only, the sessions, commits and versions from every Mac in Echo's backup",
        ai="AI", ask="Where did we leave off? Carry on.",
        mid="ech command + skill",
        groups=[("Find and read", [("find", "search"), ("segs", "segments"), ("read", "full text")]),
                ("Pick up", [("context", "continue a session"), ("resume", "reopen command")]),
                ("Weekly report", [("list", "sessions, commits, versions"), ("--detail", "what each part did")]),
                ("Tidy folders", [("mv", "rename or move; sessions and memory follow")]),
                ("Back up", [("backup", "back up now"), ("index", "update index")])],
        bottom="Echo backup (iCloud Drive) and local index",
        chips=["Sessions from every Mac", "Commits and versions", "Recaps and summaries"],
        side=["Queries are read-only", "Secrets masked before backup"],
    ),
}

SANS = '-apple-system,BlinkMacSystemFont,&quot;PingFang SC&quot;,&quot;Helvetica Neue&quot;,sans-serif'
MONO = 'ui-monospace,&quot;SF Mono&quot;,Menlo,monospace'


def tw(s, fs, mono=False):
    w = 0
    for ch in s:
        if unicodedata.east_asian_width(ch) in "WF":
            w += fs
        elif mono:
            w += fs * 0.6
        elif ch in "il.,'|!:;":
            w += fs * 0.28
        elif ch == " ":
            w += fs * 0.28
        elif ch.isupper() or ch in "mw":
            w += fs * 0.72
        else:
            w += fs * 0.575
    return w


CLAUDE = '<g transform="translate({x} {y}) scale(.75)"><g transform="translate(1.2 .75) scale(.9)"><path fill-rule="evenodd" d="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z" fill="#D97757"/></g></g>'
CODEX = '<g transform="translate({x} {y}) scale(.75)"><path d="M9.064 3.344a4.578 4.578 0 0 1 2.285 -.312c1 .115 1.891 .54 2.673 1.275 .01 .01 .024 .017 .037 .021a.09 .09 0 0 0 .043 0 4.55 4.55 0 0 1 3.046 .275l.047 .022 .116 .057a4.581 4.581 0 0 1 2.188 2.399c.209 .51 .313 1.041 .315 1.595a4.24 4.24 0 0 1 -.134 1.223 .123 .123 0 0 0 .03 .115c.594 .607 .988 1.33 1.183 2.17 .289 1.425 -.007 2.71 -.887 3.854l-.136 .166a4.548 4.548 0 0 1 -2.201 1.388 .123 .123 0 0 0 -.081 .076c-.191 .551 -.383 1.023 -.74 1.494 -.9 1.187 -2.222 1.846 -3.711 1.838 -1.187 -.006 -2.239 -.44 -3.157 -1.302a.107 .107 0 0 0 -.105 -.024c-.388 .125 -.78 .143 -1.204 .138a4.441 4.441 0 0 1 -1.945 -.466 4.544 4.544 0 0 1 -1.61 -1.335c-.152 -.202 -.303 -.392 -.414 -.617a5.81 5.81 0 0 1 -.37 -.961 4.582 4.582 0 0 1 -.014 -2.298 .124 .124 0 0 0 .006 -.056 .085 .085 0 0 0 -.027 -.048 4.467 4.467 0 0 1 -1.034 -1.651 3.896 3.896 0 0 1 -.251 -1.192 5.189 5.189 0 0 1 .141 -1.6c.337 -1.112 .982 -1.985 1.933 -2.618 .212 -.141 .413 -.251 .601 -.33 .215 -.089 .43 -.164 .646 -.227a.098 .098 0 0 0 .065 -.066 4.51 4.51 0 0 1 .829 -1.615 4.535 4.535 0 0 1 1.837 -1.388zm3.482 10.565a.637 .637 0 0 0 0 1.272h3.636a.637 .637 0 1 0 0 -1.272h-3.636zM8.462 9.23a.637 .637 0 0 0 -1.106 .631l1.272 2.224 -1.266 2.136a.636 .636 0 1 0 1.095 .649l1.454 -2.455a.636 .636 0 0 0 .005 -.64L8.462 9.23z" fill="url(#cx)"/></g>'

# 底层三个小图标（24 格，描边）
ICONS = [
    '<path d="M4.5 6.5a2 2 0 0 1 2-2h11a2 2 0 0 1 2 2v7.5a2 2 0 0 1-2 2H10l-4 3.5V16h0.5a2 2 0 0 1-2-2z"/>',
    '<circle cx="12" cy="12" r="3.2"/><path d="M3.5 12h5.3M15.2 12h5.3"/>',
    '<path d="M5 5.5h14M5 10h14M5 14.5h9M5 19h6"/>',
]
CHECK = '<path d="m5 12.5 4.5 4.5L19 7.5"/>'


def build(lang, theme):
    T, C = TEXT[lang], THEMES[theme]
    W = 880
    o = []
    add = o.append
    pad = 20

    def text(x, y, s, fs, fill, weight=None, mono=False, anchor=None):
        a = f' font-size="{fs}" fill="{fill}"'
        if weight:
            a += f' font-weight="{weight}"'
        if mono:
            a += ' class="m"'
        if anchor:
            a += f' text-anchor="{anchor}"'
        add(f'<text x="{x:.1f}" y="{y:.1f}"{a}>{escape(s)}</text>')

    def icon(path, x, y, size, color):
        s = size / 24
        add(f'<g transform="translate({x:.1f} {y:.1f}) scale({s:.4f})" fill="none" stroke="{color}" '
            f'stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">{path}</g>')

    def arrow(y0, y1):
        add(f'<line x1="{W/2}" y1="{y0}" x2="{W/2}" y2="{y1-6}" stroke="{C["arrow"]}" stroke-width="1.2"/>')
        add(f'<path d="M{W/2-5} {y1-7} L{W/2+5} {y1-7} L{W/2} {y1} z" fill="{C["arrow"]}"/>')

    # 第一层：AI
    y = 1
    h1 = 76
    add(f'<rect x="0.5" y="{y}" width="{W-1}" height="{h1}" rx="12" fill="{C["card"]}" stroke="{C["line"]}"/>')
    text(pad, y + 27, T["ai"], 13, C["acc"], 700)
    cx = pad
    for name, logo in (("Claude Code", CLAUDE), ("Codex", CODEX)):
        wch = 4 + 18 + 6 + tw(name, 12.5) + 11
        add(f'<rect x="{cx}" y="{y+38}" width="{wch:.1f}" height="24" rx="12" fill="{C["chip"]}"/>')
        add(logo.format(x=cx + 5, y=y + 41))
        text(cx + 28, y + 54.5, name, 12.5, C["ink"], 500)
        cx += wch + 6
    bw = tw(T["ask"], 13) + 26
    bx, by, bh = W - pad - bw, y + 20, 36
    r, rs = 12, 3
    add(f'<path d="M{bx+r} {by} H{bx+bw-r} a{r} {r} 0 0 1 {r} {r} V{by+bh-r} a{r} {r} 0 0 1 -{r} {r} '
        f'H{bx+rs} a{rs} {rs} 0 0 1 -{rs} -{rs} V{by+r} a{r} {r} 0 0 1 {r} -{r} z" fill="{C["bubble"]}"/>')
    text(bx + 13, by + 23, T["ask"], 13, C["ink"])
    y += h1
    arrow(y, y + 24)
    y += 24

    # 第二层：ech 命令 + skill
    groups = T["groups"]
    rows = (len(groups) + 1) // 2
    rowh = 52
    h2 = 44 + rows * rowh + 4
    add(f'<rect x="0.5" y="{y}" width="{W-1}" height="{h2}" rx="12" fill="{C["mid"]}" stroke="{C["midline"]}"/>')
    text(pad, y + 27, T["mid"], 13, C["acc"], 700)
    colw = (W - pad * 2 - 24) / 2
    for i, (title, cmds) in enumerate(groups):
        gx = pad + (i % 2) * (colw + 24)
        gy = y + 44 + (i // 2) * rowh
        text(gx, gy + 13, title, 12.5, C["ink"], 600)
        cx = gx
        for code, desc in cmds:
            w = 8 + tw(code, 12, True) + 5 + tw(desc, 11.5) + 8
            add(f'<rect x="{cx:.1f}" y="{gy+21}" width="{w:.1f}" height="23" rx="5" fill="{C["cmdbg"]}" stroke="{C["cmdline"]}"/>')
            text(cx + 8, gy + 37, code, 12, C["acc"], 500, mono=True)
            text(cx + 8 + tw(code, 12, True) + 5, gy + 37, desc, 11.5, C["ink2"])
            cx += w + 6
    y += h2
    arrow(y, y + 24)
    y += 24

    # 第三层：回响备份
    h3 = 76
    add(f'<rect x="0.5" y="{y}" width="{W-1}" height="{h3}" rx="12" fill="{C["card"]}" stroke="{C["line"]}"/>')
    text(pad, y + 27, T["bottom"], 13, C["acc"], 700)
    cx = pad
    for name, ic in zip(T["chips"], ICONS):
        wch = 6 + 15 + 6 + tw(name, 12.5) + 11
        add(f'<rect x="{cx:.1f}" y="{y+38}" width="{wch:.1f}" height="24" rx="12" fill="{C["chip"]}"/>')
        icon(ic, cx + 7, y + 42.5, 15, C["acc"])
        text(cx + 27, y + 54.5, name, 12.5, C["ink"], 500)
        cx += wch + 6
    sw = max(tw(s, 12.5) for s in T["side"]) + 20
    for k, s in enumerate(T["side"]):
        sy = y + 22 + k * 24
        icon(CHECK, W - pad - sw, sy, 14, C["acc"])
        text(W - pad - sw + 20, sy + 11.5, s, 12.5, C["ink2"])
    y += h3 + 1

    head = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {y}" width="{W}" height="{y}" '
            f'role="img" aria-label="{escape(T["aria"])}">\n'
            f'<style>text{{font-family:{SANS};white-space:pre}}.m{{font-family:{MONO}}}</style>\n'
            '<defs><linearGradient id="cx" gradientUnits="userSpaceOnUse" x1="12" x2="12" y1="3" y2="21">'
            '<stop stop-color="#B1A7FF"/><stop offset=".5" stop-color="#7A9DFF"/><stop offset="1" stop-color="#3941FF"/>'
            '</linearGradient></defs>\n')
    return head + "\n".join(o) + "\n</svg>\n"


for lang in ("zh", "en"):
    for theme in ("light", "dark"):
        name = f"ech-arch-{theme}.svg" if lang == "zh" else f"ech-arch-en-{theme}.svg"
        with open(f"{OUT}/{name}", "w") as f:
            f.write(build(lang, theme))
        print(name)
