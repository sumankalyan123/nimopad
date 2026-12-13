#!/usr/bin/env python3
"""Adds a release to the update feed (website/appcast.xml) and the download page
(website/index.html). Called by tools/release.sh."""
import argparse
import html
import os
import re
from email.utils import formatdate

p = argparse.ArgumentParser()
p.add_argument("--version", required=True)
p.add_argument("--build", required=True)
p.add_argument("--min-macos", required=True)
p.add_argument("--dmg", required=True)
p.add_argument("--signature", required=True, help='sign_update output: sparkle:edSignature="…" length="…"')
p.add_argument("--site-url", required=True)
p.add_argument("--downloads-url", required=True, help="GitHub Releases download base: …/releases/download")
p.add_argument("--changelog", required=True)
p.add_argument("--site", required=True)
a = p.parse_args()

dmg_name = os.path.basename(a.dmg)
# The .dmg is attached to the GitHub release "v<version>" (tools/publish.sh puts it there).
url = f"{a.downloads_url.rstrip('/')}/v{a.version}/{dmg_name}"


def notes_for(version: str) -> tuple[str, str]:
    """(date, markdown) of the CHANGELOG section for `version`."""
    text = open(a.changelog, encoding="utf-8").read()
    m = re.search(rf"^## v?{re.escape(version)}\b([^\n]*)\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    if not m:
        raise SystemExit(f"No CHANGELOG section for {version}")
    # " — 2026-12-12" or " (2026-12-12)" → "2026-12-12"
    date = re.sub(r"^[\s—–\-]+|[()]", "", m.group(1)).strip()
    return date, m.group(2).strip()


def markdown_to_html(md: str) -> str:
    """Just enough Markdown for release notes: ### headings, - bullets, **bold**, `code`."""
    def inline(s: str) -> str:
        s = html.escape(s)
        s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
        s = re.sub(r"`(.+?)`", r"<code>\1</code>", s)
        return s
    out, in_list = [], False
    for line in md.splitlines():
        t = line.strip()
        if t.startswith(("- ", "* ")):
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{inline(t[2:])}</li>")
            continue
        if in_list:
            out.append("</ul>")
            in_list = False
        if t.startswith("#"):
            out.append(f"<h3>{inline(t.lstrip('#').strip())}</h3>")
        elif t:
            out.append(f"<p>{inline(t)}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)


date, notes = notes_for(a.version)
notes_html = markdown_to_html(notes)

# --- The update feed -------------------------------------------------------------------
feed = os.path.join(a.site, "appcast.xml")
if os.path.exists(feed):
    xml = open(feed, encoding="utf-8").read()
else:
    xml = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Nimopad</title>
    <link>{site}</link>
    <description>Updates for Nimopad</description>
    <language>en</language>
  </channel>
</rss>
""".replace("{site}", a.site_url)

# One item per version: replace this version's item if it's already there.
xml = re.sub(rf"\s*<item>(?:(?!</item>).)*<sparkle:shortVersionString>{re.escape(a.version)}</sparkle:shortVersionString>.*?</item>",
             "", xml, flags=re.S)
item = f"""
    <item>
      <title>Nimopad {a.version}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{a.build}</sparkle:version>
      <sparkle:shortVersionString>{a.version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{a.min_macos}</sparkle:minimumSystemVersion>
      <description><![CDATA[
{notes_html}
      ]]></description>
      <enclosure url="{html.escape(url)}" type="application/octet-stream" {a.signature.strip()} />
    </item>"""
# Newest first, right after the channel's own fields.
xml = re.sub(r"(<language>.*?</language>)", lambda m: m.group(1) + item, xml, count=1, flags=re.S)
open(feed, "w", encoding="utf-8").write(xml)

# --- The download page -----------------------------------------------------------------
page = os.path.join(a.site, "index.html")
if os.path.exists(page):
    text = open(page, encoding="utf-8").read()
    size_mb = os.path.getsize(a.dmg) / 1_000_000
    replacements = {
        "version": a.version,
        "download": url,
        "size": f"{size_mb:.1f} MB",
        "date": date,
        "min-macos": a.min_macos.split(".")[0],
        "notes": notes_html,
    }
    for key, value in replacements.items():
        text = re.sub(rf"(<!--{key}-->).*?(<!--/{key}-->)", lambda m: m.group(1) + value + m.group(2), text, flags=re.S)
        text = re.sub(rf'(data-{key}=")[^"]*(")', lambda m: m.group(1) + value + m.group(2), text)
    # The button's link follows data-download.
    text = re.sub(r'href="[^"]*"(\s+data-download="([^"]*)")', lambda m: f'href="{m.group(2)}"{m.group(1)}', text)
    open(page, "w", encoding="utf-8").write(text)

print(f"feed: {feed}\npage: {page}\ndownload url: {url}")
