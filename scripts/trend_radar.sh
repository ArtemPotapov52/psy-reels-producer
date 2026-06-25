#!/bin/bash
# РАДАР ТРЕНДОВ — ниша психологии. TikTok-вотчлист + Instagram-вотчлист + YouTube-поиск.
# Ранжирует по охват/ПДП (выстрелил относительно размера канала).
# Usage: trend_radar.sh [TOP] [MINTT] [MINYT] [DAYS]   (по умолч. 10 20000 100000 3)
set -euo pipefail
TOP="${1:-10}"; MINTT="${2:-20000}"; MINYT="${3:-100000}"; DAYS="${4:-3}"
SD="$(cd "$(dirname "$0")/.." && pwd)"
WATCH_TT="$SD/references/trend_watchlist.txt"
WATCH_IG="$SD/references/trend_watchlist_ig.txt"
KW="$SD/references/trend_keywords.txt"
ULTRA="$SD/references/trend_ultra.txt"
SEEN="$SD/.trend_seen.txt"
CACHE="$SD/.last_trends.txt"
TT="$(mktemp)"; YT="$(mktemp)"; IG="$(mktemp)"
SHORT="$(mktemp)"; FOLL="$(mktemp)"
touch "$SEEN"
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
command -v yt-dlp >/dev/null || { echo "Нет yt-dlp. Установи: brew install yt-dlp"; exit 1; }

echo ">> Сканирую TikTok-вотчлист..."
while IFS= read -r ch; do
  [[ -z "$ch" || "$ch" == \#* ]] && continue
  yt-dlp --flat-playlist --playlist-end 50 --dump-json "$ch" 2>/dev/null >> "$TT" || true
done < "$WATCH_TT"

echo ">> Сканирую Instagram-вотчлист..."
while IFS= read -r ch; do
  [[ -z "$ch" || "$ch" == \#* ]] && continue
  handle="${ch#@}"
  yt-dlp --flat-playlist --playlist-end 30 --dump-json \
    "https://www.instagram.com/${handle}/" 2>/dev/null >> "$IG" || true
done < "$WATCH_IG"

echo ">> Ищу по ключевикам на YouTube..."
while IFS= read -r q; do
  [[ -z "$q" || "$q" == \#* ]] && continue
  echo "   - $q"
  yt-dlp --flat-playlist --dump-json "ytsearch10:$q" 2>/dev/null >> "$YT" || true
done < "$KW"

# --- Stage 1: кандидаты + предварительный ранг ---
python3 - "$TT" "$IG" "$YT" "$MINTT" "$MINYT" "$SEEN" "$ULTRA" "$SHORT" "$DAYS" <<'PY'
import json, sys, statistics
from datetime import datetime, timezone
tt_f, ig_f, yt_f, mintt, minyt, seenf, ultraf, short, days = sys.argv[1:10]
mintt, minyt, days = int(mintt), int(minyt), int(days)
now = datetime.now(timezone.utc)

def age_of(d):
    ts = d.get('timestamp')
    if ts:
        try: return (now - datetime.fromtimestamp(ts, timezone.utc)).days
        except: pass
    ud = d.get('upload_date')
    if ud:
        try: return (now - datetime.strptime(ud, "%Y%m%d").replace(tzinfo=timezone.utc)).days
        except: pass
    return None

seen = set(x.strip() for x in open(seenf) if x.strip())
ultra = [x.strip().lower().lstrip('@') for x in open(ultraf) if x.strip() and not x.startswith('#')]

def is_ultra(name):
    n = (name or '').lower()
    return any(u and u in n for u in ultra)

BRANDS = ['google', 'openai', 'microsoft', 'anthropic', 'meta ', 'apple', 'samsung',
          'adobe', 'harvard', 'springer', 'elsevier', 'university', 'academia']

def is_brand(name):
    n = (name or '').lower()
    return any(b in n for b in BRANDS)

cand = []

# TikTok: ранг = охват/медиана канала
chan = {}
for l in open(tt_f):
    try: d = json.loads(l)
    except: continue
    if d.get('view_count') is None: continue
    chan.setdefault(d.get('uploader') or '?', []).append(d)
for up, vids in chan.items():
    med = statistics.median([v['view_count'] for v in vids]) or 1
    for d in vids:
        v = d['view_count']
        if v < mintt: continue
        cand.append({'plat': 'TT', 'id': d.get('id'), 'ch': up,
            'churl': f"https://www.tiktok.com/@{up}",
            'title': (d.get('title') or '')[:70], 'views': v,
            'date': d.get('upload_date') or '',
            'url': f"https://www.tiktok.com/@{up}/video/{d.get('id')}",
            'score': v / med, 'age': age_of(d)})

# Instagram: ранг = охват/медиана канала
ig_chan = {}
for l in open(ig_f):
    try: d = json.loads(l)
    except: continue
    if d.get('view_count') is None: continue
    ig_chan.setdefault(d.get('uploader') or d.get('channel') or '?', []).append(d)
for up, vids in ig_chan.items():
    med = statistics.median([v['view_count'] for v in vids]) or 1
    for d in vids:
        v = d['view_count']
        if v < mintt: continue  # используем тот же минимум, что и TikTok
        vid_id = d.get('id') or ''
        url = d.get('url') or d.get('webpage_url') or f"https://www.instagram.com/p/{vid_id}/"
        cand.append({'plat': 'IG', 'id': vid_id, 'ch': up,
            'churl': f"https://www.instagram.com/{up.lstrip('@')}/",
            'title': (d.get('title') or d.get('description') or '')[:70], 'views': v,
            'date': d.get('upload_date') or '',
            'url': url, 'score': v / med, 'age': age_of(d)})

# YouTube: ранг = охват
for l in open(yt_f):
    try: d = json.loads(l)
    except: continue
    v = d.get('view_count') or 0
    if v < minyt: continue
    cand.append({'plat': 'YT', 'id': d.get('id'),
        'ch': d.get('channel') or d.get('uploader') or '?',
        'churl': d.get('channel_url') or d.get('uploader_url') or '',
        'title': (d.get('title') or '')[:70], 'views': v,
        'date': d.get('upload_date') or '',
        'url': d.get('url') or f"https://youtu.be/{d.get('id')}",
        'score': v, 'age': None})

# свежесть TT + IG: авто-расширяем окно
fresh = [c for c in cand if c['plat'] in ('TT', 'IG') and c['age'] is not None]
eff = days
for dthr in [days, 7, 14, 30, 99999]:
    if len([c for c in fresh if c['age'] <= dthr]) >= 5 or dthr == 99999:
        eff = dthr; break
cand = [c for c in cand if c['plat'] == 'YT' or (c['age'] is not None and c['age'] <= eff)]
import sys as _s; _s.stderr.write(f"[radar] окно свежести: {eff} дн.\n")

seen_ids = set(); uniq = []
for c in sorted(cand, key=lambda x: -x['score']):
    if not c['id'] or c['id'] in seen_ids: continue
    if is_brand(c['ch']): continue
    seen_ids.add(c['id'])
    if c['id'] in seen and not is_ultra(c['ch']): continue
    uniq.append(c)

tt = [c for c in uniq if c['plat'] == 'TT'][:10]
ig = [c for c in uniq if c['plat'] == 'IG'][:10]
yt = [c for c in uniq if c['plat'] == 'YT'][:12]
out = open(short, 'w')
for c in tt + ig + yt:
    out.write("\t".join([c['plat'], c['id'] or '', c['ch'], c['churl'], c['url'],
        str(c['views']), c['date'], f"{c['score']:.2f}", c['title']]) + "\n")
PY

# --- Stage 2: ПДП (подписчики) для каждого канала ---
echo ">> Достаю число подписчиков..."
CHC="$(mktemp)"
while IFS=$'\t' read -r plat id ch churl url views date score title; do
  key="${plat}|${ch}"
  f=$(grep -F "${key}	" "$CHC" 2>/dev/null | head -1 | cut -f2)
  if [ -z "$f" ]; then
    if [ "$plat" = "TT" ]; then
      f=$(curl -s --max-time 10 -A "$UA" "$churl" 2>/dev/null \
          | grep -oE '"followerCount":[0-9]+' | head -1 | grep -oE '[0-9]+')
    elif [ "$plat" = "IG" ]; then
      # Instagram: пробуем yt-dlp meta, затем curl scrape
      handle="${ch#@}"
      f=$(yt-dlp --playlist-items 0 --dump-single-json \
          "https://www.instagram.com/${handle}/" 2>/dev/null \
          | python3 -c "import json,sys; d=json.load(sys.stdin); \
            print(d.get('channel_follower_count') or d.get('followers_count') or '')" \
          2>/dev/null || true)
      if [ -z "$f" ]; then
        f=$(curl -s --max-time 10 -A "$UA" \
            "https://www.instagram.com/${handle}/" 2>/dev/null \
            | grep -oE '"follower_count":[0-9]+' | head -1 | grep -oE '[0-9]+')
      fi
    elif [ -n "$churl" ]; then
      f=$(yt-dlp --playlist-items 0 --dump-single-json "$churl" 2>/dev/null \
          | python3 -c "import json,sys; print(json.load(sys.stdin).get('channel_follower_count') or '')" \
          2>/dev/null || true)
    fi
    [ -z "$f" ] && f=0
    printf '%s\t%s\n' "$key" "$f" >> "$CHC"
  fi
  printf '%s\t%s\n' "$id" "$f" >> "$FOLL"
done < "$SHORT"
rm -f "$CHC"

# --- Stage 3: финальный ранг + таблица ---
python3 - "$SHORT" "$FOLL" "$TOP" "$SEEN" "$CACHE" <<'PY'
import sys
short, follf, top, seenf, cache = sys.argv[1:6]; top = int(top)
foll = {}
for l in open(follf):
    p = l.rstrip("\n").split("\t")
    if len(p) == 2 and p[1].isdigit(): foll[p[0]] = int(p[1])
rows = []
for l in open(short):
    p = l.rstrip("\n").split("\t")
    if len(p) < 9: continue
    plat, id, ch, churl, url, views, date, score, title = p
    views = int(views); f = foll.get(id, 0)
    try: score = float(score)
    except: score = 0
    ratio = (views / f) if f else 0
    rank = ratio if f else score
    rows.append((rank, ratio, plat, id, ch, url, views, f, date, title))

rows.sort(key=lambda x: x[0], reverse=True)
tt = [r for r in rows if r[2] == 'TT']
ig = [r for r in rows if r[2] == 'IG']
yt = [r for r in rows if r[2] == 'YT']
# гарантируем микс: TT + IG приоритет, YT добирает
third = max(2, top // 3)
mix = tt[:third] + ig[:third] + yt[:top - len(tt[:third]) - len(ig[:third])]
ids = set(x[3] for x in mix)
for r in rows:
    if len(mix) >= top: break
    if r[3] not in ids: mix.append(r); ids.add(r[3])
rows = sorted(mix, key=lambda x: x[0], reverse=True)[:top]

def fmtd(s):
    return f"{s[6:8]}.{s[4:6]}.{s[0:4]}" if len(s) == 8 else "—"
def k(n):
    return f"{n/1_000_000:.1f}M" if n >= 1_000_000 else (f"{n//1000}k" if n >= 1000 else str(n))
out = []
def w(s=""): print(s); out.append(s)
w(f"=== РАДАР ТРЕНДОВ — ПСИХОЛОГИЯ: ТОП-{len(rows)} роликов ===\n")
w("| # | Дата | Охват | ПДП | ×отн | Канал | Название | Ссылка |")
w("|---|---|---|---|---|---|---|---|")
for i, (rank, ratio, plat, id, ch, url, views, f, date, title) in enumerate(rows, 1):
    rt = f"x{ratio:.0f}" if f else "—"
    fp = k(f) if f else "—"
    w(f"| {i} | {fmtd(date)} | {k(views)} | {fp} | {rt} | {plat}:{ch} | {title} | {url} |")
open(cache, "w").write("\n".join(out))
seen = [x.strip() for x in open(seenf) if x.strip()]
seen += [r[3] for r in rows]
open(seenf, "w").write("\n".join(seen[-800:]))
PY
rm -f "$TT" "$IG" "$YT" "$SHORT" "$FOLL"
echo ""
echo ">> Готово. Результат в .last_trends.txt. Показанное записано в память."
