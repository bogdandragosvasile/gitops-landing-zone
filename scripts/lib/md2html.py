#!/usr/bin/env python3
"""Minimal, dependency-free Markdown → HTML for the portal manual.

docs/MANUAL.md is the single source; this renders it into the self-contained
manual.html that the portal image serves (no CDN, works offline).

Supported: ATX headings (with anchors), paragraphs, fenced code blocks,
GitHub tables, nested -/*/1. lists, > blockquotes (incl. [!NOTE] callouts),
horizontal rules, inline `code`, **bold**, *italic*, [links](url).

    python3 scripts/lib/md2html.py docs/MANUAL.md > manual.html
"""
from __future__ import annotations

import html
import re
import sys

INLINE_CODE = re.compile(r"`([^`]+)`")
LINK = re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)")
BOLD = re.compile(r"\*\*([^*]+)\*\*")
ITALIC = re.compile(r"(?<![*\w])\*([^*\s][^*]*)\*(?!\*)")


def slug(text: str) -> str:
    s = re.sub(r"<[^>]+>", "", text).lower()
    s = re.sub(r"[^a-z0-9\s-]", "", s)
    return re.sub(r"\s+", "-", s.strip())


def inline(text: str) -> str:
    codes: list[str] = []

    def stash(m: re.Match) -> str:
        codes.append(f"<code>{html.escape(m.group(1))}</code>")
        return f"\x00{len(codes) - 1}\x00"

    text = INLINE_CODE.sub(stash, text)
    text = html.escape(text, quote=False)
    text = LINK.sub(lambda m: f'<a href="{html.escape(m.group(2))}">{m.group(1)}</a>', text)
    text = BOLD.sub(r"<strong>\1</strong>", text)
    text = ITALIC.sub(r"<em>\1</em>", text)
    return re.sub(r"\x00(\d+)\x00", lambda m: codes[int(m.group(1))], text)


def render(md: str) -> tuple[str, list[tuple[int, str, str]]]:
    lines = md.splitlines()
    out: list[str] = []
    toc: list[tuple[int, str, str]] = []
    i = 0
    para: list[str] = []

    def flush_para() -> None:
        if para:
            out.append(f"<p>{inline(' '.join(para))}</p>")
            para.clear()

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if stripped.startswith("```"):
            flush_para()
            lang = stripped[3:].strip()
            body = []
            i += 1
            while i < len(lines) and not lines[i].strip().startswith("```"):
                body.append(lines[i])
                i += 1
            cls = f' class="lang-{html.escape(lang)}"' if lang else ""
            out.append(f"<pre><code{cls}>{html.escape(chr(10).join(body))}</code></pre>")
            i += 1
            continue

        m = re.match(r"^(#{1,6})\s+(.*)$", line)
        if m:
            flush_para()
            level, text = len(m.group(1)), m.group(2).strip()
            anchor = slug(text)
            if level in (2, 3):
                toc.append((level, anchor, inline(text)))
            out.append(f'<h{level} id="{anchor}">{inline(text)}</h{level}>')
            i += 1
            continue

        if re.match(r"^\s*(---|\*\*\*)\s*$", line):
            flush_para()
            out.append("<hr>")
            i += 1
            continue

        if stripped.startswith("|") and i + 1 < len(lines) and re.match(r"^\s*\|?\s*:?-{3,}", lines[i + 1]):
            flush_para()
            cells = lambda row: [c.strip() for c in row.strip().strip("|").split("|")]  # noqa: E731
            head = cells(line)
            i += 2
            rows = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(cells(lines[i]))
                i += 1
            out.append("<table><thead><tr>" + "".join(f"<th>{inline(c)}</th>" for c in head) + "</tr></thead><tbody>")
            for r in rows:
                out.append("<tr>" + "".join(f"<td>{inline(c)}</td>" for c in r) + "</tr>")
            out.append("</tbody></table>")
            continue

        if stripped.startswith(">"):
            flush_para()
            quote = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                quote.append(lines[i].strip()[1:].strip())
                i += 1
            kind = ""
            cm = re.match(r"^\[!(NOTE|TIP|WARNING|IMPORTANT|CAUTION)\]\s*$", quote[0]) if quote else None
            if cm:
                kind = cm.group(1).lower()
                quote = quote[1:]
            body, _ = render("\n".join(quote))
            cls = f' class="callout {kind}"' if kind else ""
            out.append(f"<blockquote{cls}>{body}</blockquote>")
            continue

        if re.match(r"^\s*([-*]|\d+\.)\s+", line):
            flush_para()
            block = []
            while i < len(lines) and (re.match(r"^\s*([-*]|\d+\.)\s+", lines[i]) or (lines[i].startswith("  ") and lines[i].strip())):
                block.append(lines[i])
                i += 1
            out.append(render_list(block))
            continue

        if not stripped:
            flush_para()
        else:
            para.append(stripped)
        i += 1

    flush_para()
    return "\n".join(out), toc


def render_list(block: list[str]) -> str:
    """Nested lists by indentation (2+ spaces = one level)."""
    html_out: list[str] = []
    stack: list[tuple[int, str]] = []
    for raw in block:
        m = re.match(r"^(\s*)([-*]|\d+\.)\s+(.*)$", raw)
        if not m:  # continuation line
            if html_out:
                html_out[-1] = html_out[-1].removesuffix("</li>") + " " + inline(raw.strip()) + "</li>"
            continue
        indent, marker, text = len(m.group(1)), m.group(2), m.group(3)
        tag = "ol" if marker[0].isdigit() else "ul"
        while stack and indent < stack[-1][0]:
            html_out.append(f"</{stack.pop()[1]}>")
        if not stack or indent > stack[-1][0]:
            stack.append((indent, tag))
            html_out.append(f"<{tag}>")
        html_out.append(f"<li>{inline(text)}</li>")
    while stack:
        html_out.append(f"</{stack.pop()[1]}>")
    return "\n".join(html_out)


PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<style>
  :root {{ --bg:#0f1117; --fg:#e6e8ee; --muted:#9aa3b2; --card:#171a23; --border:#262b38; --accent:#6ea8fe; --code:#1d2130; }}
  :root[data-theme=light] {{ --bg:#fafbfc; --fg:#1d2330; --muted:#5b6475; --card:#fff; --border:#e3e6ec; --accent:#2f6fde; --code:#f2f4f8; }}
  * {{ box-sizing:border-box }}
  body {{ margin:0; background:var(--bg); color:var(--fg); font:15px/1.6 system-ui, -apple-system, "Segoe UI", sans-serif; }}
  .layout {{ display:grid; grid-template-columns: 280px minmax(0, 1fr); max-width:1280px; margin:0 auto; }}
  nav {{ position:sticky; top:0; height:100vh; overflow:auto; padding:24px 16px; border-right:1px solid var(--border); font-size:14px; }}
  nav a {{ display:block; color:var(--muted); text-decoration:none; padding:3px 0; }}
  nav a.l3 {{ padding-left:14px; font-size:13px; }}
  nav a:hover {{ color:var(--accent); }}
  main {{ padding:32px 48px 96px; min-width:0; }}
  h1,h2,h3 {{ line-height:1.25; }} h2 {{ margin-top:2.2em; padding-top:.6em; border-top:1px solid var(--border); }}
  a {{ color:var(--accent); }}
  code {{ background:var(--code); padding:.1em .35em; border-radius:4px; font-size:.92em; }}
  pre {{ background:var(--code); padding:14px 16px; border-radius:8px; overflow:auto; border:1px solid var(--border); }}
  pre code {{ background:none; padding:0; }}
  table {{ border-collapse:collapse; width:100%; margin:1em 0; font-size:14px; }}
  th,td {{ border:1px solid var(--border); padding:6px 10px; text-align:left; vertical-align:top; }}
  th {{ background:var(--card); }}
  blockquote {{ margin:1em 0; padding:.4em 1em; border-left:4px solid var(--border); color:var(--muted); background:var(--card); border-radius:0 6px 6px 0; }}
  blockquote.note, blockquote.tip {{ border-color:var(--accent); }}
  blockquote.warning, blockquote.caution, blockquote.important {{ border-color:#e0a030; }}
  .top {{ display:flex; justify-content:space-between; align-items:center; }}
  button {{ background:var(--card); color:var(--fg); border:1px solid var(--border); border-radius:6px; padding:4px 10px; cursor:pointer; }}
  @media (max-width: 900px) {{ .layout {{ grid-template-columns: 1fr; }} nav {{ position:static; height:auto; border-right:0; }} main {{ padding:20px; }} }}
</style>
</head>
<body>
<div class="layout">
<nav><div class="top"><a href="/">&larr; Portal</a><button id="theme">theme</button></div><hr>{toc}</nav>
<main>{body}</main>
</div>
<script>
  (function () {{
    var root = document.documentElement, k = 'portal-theme';
    if (localStorage.getItem(k) === 'light') root.dataset.theme = 'light';
    document.getElementById('theme').onclick = function () {{
      var light = root.dataset.theme !== 'light';
      root.dataset.theme = light ? 'light' : '';
      localStorage.setItem(k, light ? 'light' : 'dark');
    }};
  }})();
</script>
</body>
</html>
"""


def main() -> None:
    src = sys.argv[1] if len(sys.argv) > 1 else "docs/MANUAL.md"
    with open(src, encoding="utf-8") as fh:
        md = fh.read()
    body, toc = render(md)
    title_m = re.search(r"^#\s+(.*)$", md, re.M)
    title = html.escape(title_m.group(1)) if title_m else "Manual"
    toc_html = "\n".join(f'<a class="l{lvl}" href="#{a}">{t}</a>' for lvl, a, t in toc)
    sys.stdout.write(PAGE.format(title=title, toc=toc_html, body=body))


if __name__ == "__main__":
    main()
