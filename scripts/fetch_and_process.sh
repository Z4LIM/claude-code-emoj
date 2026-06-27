#!/usr/bin/env bash
set -euo pipefail

SRC_FILE="sources/rullerzhou-afk-clawd-on-desk-gif-sources.txt"
RAW_DIR="work/raw"
OUT_DIR="assets/animated"
STATIC_DIR="assets/static"
ZIP_DIR="zips"

mkdir -p "$RAW_DIR" "$OUT_DIR" "$STATIC_DIR" "$ZIP_DIR"

echo "Starting download of sources from $SRC_FILE"
count=0
while IFS= read -r url || [ -n "$url" ]; do
  url="$(echo "$url" | sed 's/[\r\n]\+//g')"
  [ -z "$url" ] && continue
  case "$url" in
    \#*) continue ;;
  esac
  filename=$(basename "${url%%\?*}")
  out="$RAW_DIR/$filename"
  if [ -f "$out" ]; then
    echo "Already downloaded $filename"
  else
    echo "Downloading $url -> $out"
    curl -L --fail --silent --show-error "$url" -o "$out" || { echo "Failed to download: $url"; continue; }
  fi
  count=$((count+1))
done < "$SRC_FILE"

echo "Downloaded $count files to $RAW_DIR"

# Process files: scale/pad to 240x240 using ffmpeg, output gifs/webp
for f in "$RAW_DIR"/*; do
  [ -f "$f" ] || continue
  base=$(basename "$f")
  name="${base%.*}"
  ext="${base##*.}"
  # normalized output names
  out_gif="$OUT_DIR/${name}.gif"
  out_webp="$OUT_DIR/${name}.webp"

  echo "Processing $f -> $out_gif + $out_webp"

  # Use ffmpeg to scale while preserving aspect, then pad to 240x240 with transparent background
  # scale filter: scale=trunc(min(240/iw\,240/ih)*iw/2)*2:trunc(min(240/iw\,240/ih)*ih/2)*2 to ensure even dimensions
  SCALE_FILTER="scale=trunc(min(240/iw\,240/ih)*iw/2)*2:trunc(min(240/iw\,240/ih)*ih/2)*2"
  PAD_FILTER=",pad=240:240:(240-iw)/2:(240-ih)/2:color=0x00000000"

  # produce animated webp using libwebp_anim encoder
  ffmpeg -y -hide_banner -loglevel error -i "$f" -c:v libwebp_anim -filter_complex "${SCALE_FILTER}${PAD_FILTER}" -loop 0 -an "$out_webp" || echo "ffmpeg webp convert failed for $f"

  # produce gif directly from source (palettegen + paletteuse)
  ffmpeg -y -hide_banner -loglevel error -i "$f" -filter_complex "${SCALE_FILTER}${PAD_FILTER},split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse" -loop 0 "$out_gif" || echo "ffmpeg gif convert failed for $f"

  # Preserve original as backup in static dir
  cp -f "$f" "$STATIC_DIR/$base"

done

# Deduplicate by sha256 in OUT_DIR (keep first occurrence)
cd "$OUT_DIR"
if [ -d "." ]; then
  echo "Deduplicating in $OUT_DIR"
  declare -A seen
  for file in *; do
    [ -f "$file" ] || continue
    hash=$(sha256sum "$file" | awk '{print $1}')
    if [ -z "${seen[$hash]:-}" ]; then
      seen[$hash]="$file"
    else
      echo "Duplicate detected: $file (same as ${seen[$hash]}) — removing $file"
      rm -f "$file"
    fi
  done
fi
cd - >/dev/null

# Generate sources mapping: assets/manifest.csv (filename, source_url)
MANIFEST="assets/manifest.csv"
echo "filename,source_url" > "$MANIFEST"
while IFS= read -r url || [ -n "$url" ]; do
  url="$(echo "$url" | sed 's/[\r\n]\+//g')"
  [ -z "$url" ] && continue
  case "$url" in
    \#*) continue ;;
  esac
  filename=$(basename "${url%%\?*}")
  name="${filename%.*}"
  # possible outputs
  if [ -f "$OUT_DIR/${name}.webp" ]; then
    echo "${name}.webp,$url" >> "$MANIFEST"
  fi
  if [ -f "$OUT_DIR/${name}.gif" ]; then
    echo "${name}.gif,$url" >> "$MANIFEST"
  fi
done < "$SRC_FILE"

# Zip results
ZIPNAME="$ZIP_DIR/claude-stickers-$(date +%Y%m%d).zip"
mkdir -p "$ZIP_DIR"
pwsh -Command "Compress-Archive -Path '$OUT_DIR', '$STATIC_DIR', '$MANIFEST' -DestinationPath '$ZIPNAME' -Force" || echo "zip creation failed"

echo "Packaged assets into $ZIPNAME"

# Commit results back to repo
# Configure git
git config user.name "claude-import-bot"
git config user.email "claude-import-bot@users.noreply.github.com"

git add -A "$OUT_DIR" "$STATIC_DIR" "$MANIFEST" "$ZIPNAME"
if git commit -m "chore: import animated assets (processed to 240x240)"; then
  echo "Committed processed assets"
else
  echo "Nothing to commit"
fi

# push will be handled by workflow runner credentials
