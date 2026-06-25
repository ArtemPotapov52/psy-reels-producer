#!/bin/bash
# Грабит и разбирает короткое видео (TikTok/Instagram/YouTube/файл).
# Usage: analyze_video.sh <URL или путь к файлу> <короткое-имя> [out_dir]
# Выдаёт: метаданные (просмотры/лайки/сохранения), раскадровку (PNG) и транскрипцию (txt).
set -e

SRC="$1"
NAME="${2:-clip}"
OUT="${3:-./psy_analysis}"
SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Используем модель whisper из оригинального скилла, если своей нет
MODEL="$SKILL_DIR/models/ggml-small.bin"
if [ ! -f "$MODEL" ]; then
  MODEL="$HOME/.claude/skills/viral-shorts-producer/models/ggml-small.bin"
fi

if [ -z "$SRC" ]; then echo "Нужен аргумент: URL или путь к файлу"; exit 1; fi

for t in ffmpeg ffprobe; do command -v $t >/dev/null || { echo "Нет $t. Установи: brew install ffmpeg"; exit 1; }; done
HAVE_YTDLP=$(command -v yt-dlp || true)
HAVE_WHISPER=$(command -v whisper-cli || true)

mkdir -p "$OUT"
VID="$OUT/${NAME}.mp4"
SHEET="$OUT/${NAME}_раскадровка.png"
WAV="$OUT/${NAME}.wav"
TXT="$OUT/${NAME}_транскрипция"
META="$OUT/${NAME}_meta.json"

if [ -f "$SRC" ]; then
  echo ">> Локальный файл"
  ffmpeg -y -i "$SRC" -c copy "$VID" >/dev/null 2>&1 || cp "$SRC" "$VID"
else
  [ -n "$HAVE_YTDLP" ] || { echo "Нет yt-dlp для ссылок. Установи: brew install yt-dlp"; exit 1; }
  echo ">> Скачиваю метаданные..."
  yt-dlp --skip-download --dump-json "$SRC" 2>/dev/null > "$META" || echo "{}"
  echo ">> Скачиваю видео..."
  yt-dlp -f "download/bv*+ba/b" --merge-output-format mp4 -o "$VID" "$SRC" >/dev/null 2>&1 \
    || yt-dlp -f mp4 -o "$VID" "$SRC" >/dev/null 2>&1
  if ! ffprobe -v error -show_entries stream=codec_type -of csv "$VID" 2>/dev/null | grep -q audio; then
    yt-dlp -f download -o "$VID" "$SRC" >/dev/null 2>&1 || true
  fi
fi

if [ -f "$META" ]; then
python3 - "$META" <<'PY' || true
import json, sys
try: d = json.load(open(sys.argv[1]))
except: sys.exit()
def g(k): return d.get(k)
print("\n=== МЕТРИКИ ===")
print("Канал     :", g('uploader') or g('channel'))
print("Заголовок :", (g('title') or g('description') or '')[:120])
v = g('view_count') or 0; l = g('like_count') or 0; s = g('save_count') or 0
print(f"Просмотры : {v}")
print(f"Лайки     : {l}" + (f"  ({l/v*100:.1f}%)" if v else ""))
print(f"Сохранения: {s}" + (f"  ({s/v*100:.1f}%)" if v else "") + "   <- ключевой сигнал")
print(f"Репосты   : {g('repost_count')}")
print(f"Комменты  : {g('comment_count')}")
print(f"Длит/Дата : {g('duration')}s / {g('upload_date')}")
PY
fi

DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$VID" 2>/dev/null | cut -d. -f1)
[ -z "$DUR" ] && DUR=30
IV=$(python3 -c "print(max(1.0,$DUR/16))")
ffmpeg -y -i "$VID" -vf "fps=1/${IV},scale=240:-2,tile=4x4" -frames:v 1 -update 1 "$SHEET" >/dev/null 2>&1 \
  && echo ">> Раскадровка: $SHEET"

if [ -n "$HAVE_WHISPER" ] && [ -f "$MODEL" ]; then
  if ffprobe -v error -show_entries stream=codec_type -of csv "$VID" 2>/dev/null | grep -q audio; then
    ffmpeg -y -i "$VID" -vn -ar 16000 -ac 1 -c:a pcm_s16le "$WAV" >/dev/null 2>&1
    whisper-cli -m "$MODEL" -l ru -nt -otxt -of "$TXT" "$WAV" >/dev/null 2>&1 \
      && echo ">> Транскрипция: ${TXT}.txt"
  else
    echo ">> Нет аудио — смотри раскадровку."
  fi
else
  echo ">> whisper-cli или модель не найдены — пропускаю транскрипцию."
fi

echo ""
echo "=== ГОТОВО. Claude читает раскадровку (Read $SHEET) и транскрипцию, делает разбор. ==="
