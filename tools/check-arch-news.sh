#!/usr/bin/env bash
# check-arch-news.sh - live Arch news: rolling release, breaking items first
# exit 1 only when the feed itself is unreachable or unparsable
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

mkdir -p /tmp/opencode
curl -fsSL --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors https://archlinux.org/feeds/news/ -o /tmp/opencode/arch-news.xml \
  || { echo "FAIL could not fetch https://archlinux.org/feeds/news/"; exit 1; }

python3 - <<'PY'
import xml.etree.ElementTree as ET
items = ET.parse("/tmp/opencode/arch-news.xml").getroot().findall(".//item")
if not items:
    raise SystemExit("FAIL news feed contained no items")
print(f"latest {min(len(items), 5)} Arch news items (read every item newer than the last relay run before updating):")
for it in items[:5]:
    title = (it.findtext("title") or "?").strip()
    date = (it.findtext("pubDate") or "?").strip()
    print(f"  {date} | {title}")
PY
