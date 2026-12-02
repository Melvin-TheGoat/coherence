#!/usr/bin/env python3
"""
Build out/review.html: everything waiting, on one page.

The weekly sitting. Each deck shows its slides, its caption, anything the gates
flagged for a human, and the one command that posts it. Published decks drop to
the bottom so the top of the page is only what still needs you.
"""

from __future__ import annotations

import html
import json
import sys
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "out"

CSS = """
*{box-sizing:border-box}
body{margin:0;padding:32px 24px 80px;background:#14110f;color:#f0e9dc;
     font:15px/1.55 -apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif}
h1{font-size:28px;margin:0 0 4px;letter-spacing:-.02em}
.sub{color:#9a8f82;margin:0 0 32px;font-size:14px}
.deck{background:#1e1a17;border:1px solid #2e2823;border-radius:14px;
      padding:20px;margin:0 0 20px;max-width:1100px}
.deck.done{opacity:.45}
.top{display:flex;align-items:flex-start;gap:12px;flex-wrap:wrap;margin-bottom:14px}
.topic{font-size:18px;font-weight:600;flex:1;min-width:260px;letter-spacing:-.01em}
.tag{font-size:11px;text-transform:uppercase;letter-spacing:.08em;padding:4px 9px;
     border-radius:999px;background:#2e2823;color:#9a8f82;white-space:nowrap}
.tag.news{background:#1d3147;color:#8fc0f0}
.tag.live{background:#2a3d22;color:#9fd27a}
.tag.done{background:#3a3228;color:#d4af37}
.slides{display:flex;gap:10px;overflow-x:auto;padding:4px 0 10px}
.slides img{height:220px;border-radius:8px;border:1px solid #2e2823;flex:0 0 auto;background:#000}
.flag{background:#3a2f16;border-left:3px solid #d4af37;padding:8px 12px;
      border-radius:0 6px 6px 0;margin:8px 0;font-size:13px;color:#e6d2a3}
details{margin-top:10px}
summary{cursor:pointer;color:#9a8f82;font-size:13px;user-select:none}
pre{background:#14110f;border:1px solid #2e2823;border-radius:8px;padding:12px;
    white-space:pre-wrap;font-size:13px;color:#cfc5b8;margin:8px 0 0;overflow-x:auto}
code.cmd{display:block;background:#14110f;border:1px solid #2e2823;border-radius:8px;
     padding:11px 13px;font-size:12.5px;color:#9fd27a;margin-top:12px;
     font-family:ui-monospace,SFMono-Regular,Menlo,monospace;overflow-x:auto;user-select:all}
.none{color:#9a8f82;padding:40px 0}
h2{font-size:14px;text-transform:uppercase;letter-spacing:.1em;color:#9a8f82;
   margin:42px 0 16px;font-weight:600}
.rej{border-color:#4a2622}
.rej .tag{background:#4a2622;color:#e59b8f}
"""


def deck_card(folder: Path, rejected: bool = False) -> str:
    meta = {}
    mp = folder / "meta.json"
    if mp.exists():
        try:
            meta = json.loads(mp.read_text())
        except Exception:
            pass

    published = (folder / "published.json").exists()
    topic = meta.get("topic") or folder.name
    bits = [f'<div class="topic">{html.escape(topic)}</div>']

    date = folder.name[:10]
    bits.append(f'<span class="tag">{html.escape(date)}</span>')
    src = meta.get("source", "")
    if src:
        bits.append(f'<span class="tag {"news" if src == "news" else ""}">{html.escape(src)}</span>')
    if published:
        pid = json.loads((folder / "published.json").read_text()).get("media_id", "")
        bits.append(f'<span class="tag done">posted {html.escape(str(pid)[:12])}</span>')
    elif not rejected:
        bits.append('<span class="tag live">ready</span>')

    body = [f'<div class="top">{"".join(bits)}</div>']

    if rejected:
        why = (folder / "why.txt")
        if why.exists():
            for line in why.read_text().splitlines():
                body.append(f'<div class="flag">{html.escape(line)}</div>')
        deck_json = folder / "deck.json"
        if deck_json.exists():
            body.append('<details><summary>the copy it tried to write</summary>'
                        f'<pre>{html.escape(deck_json.read_text()[:4000])}</pre></details>')
        return f'<div class="deck rej">{"".join(body)}</div>'

    slides = sorted(folder.glob("slide-*.png"))
    if slides:
        imgs = "".join(
            f'<img src="{html.escape(folder.name)}/{html.escape(s.name)}" alt="{html.escape(s.stem)}" loading="lazy">'
            for s in slides)
        body.append(f'<div class="slides">{imgs}</div>')

    for f in meta.get("review_flags", []):
        body.append(f'<div class="flag">{html.escape(f)}</div>')

    cap = folder / "caption.txt"
    if cap.exists() and cap.read_text().strip():
        body.append('<details open><summary>caption</summary>'
                    f'<pre>{html.escape(cap.read_text().strip())}</pre></details>')

    if not published:
        body.append(f'<code class="cmd">./publish.py out/{html.escape(folder.name)} --yes</code>')

    return f'<div class="deck{" done" if published else ""}">{"".join(body)}</div>'


def build() -> Path:
    OUT.mkdir(exist_ok=True)
    decks = sorted((d for d in OUT.iterdir()
                    if d.is_dir() and d.name != "rejected" and not d.name.startswith(".")),
                   key=lambda d: d.name, reverse=True)
    pending = [d for d in decks if not (d / "published.json").exists()]
    posted = [d for d in decks if (d / "published.json").exists()]
    rejected = sorted((OUT / "rejected").glob("*"), reverse=True) if (OUT / "rejected").is_dir() else []

    parts = [f"<!doctype html><meta charset=utf-8><title>Otto's queue</title>",
             f"<style>{CSS}</style>",
             "<h1>Otto's queue</h1>",
             f'<p class="sub">{len(pending)} waiting, {len(posted)} posted, {len(rejected)} refused. '
             f'Built {datetime.now().astimezone():%-d %b %Y, %H:%M}.</p>']

    if pending:
        parts += [deck_card(d) for d in pending]
    else:
        parts.append('<p class="none">Nothing waiting. Run ./cron.sh to make one.</p>')

    if rejected:
        parts.append("<h2>Refused by the gates</h2>")
        parts += [deck_card(d, rejected=True) for d in rejected]
    if posted:
        parts.append("<h2>Already posted</h2>")
        parts += [deck_card(d) for d in posted]

    dest = OUT / "review.html"
    dest.write_text("\n".join(parts))
    return dest


if __name__ == "__main__":
    p = build()
    print(p)
    if "--open" in sys.argv:
        import subprocess
        subprocess.run(["open", str(p)])
