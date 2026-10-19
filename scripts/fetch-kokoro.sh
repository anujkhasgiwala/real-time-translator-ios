#!/usr/bin/env bash
# Fetches Kokoro (kokoro-multi-lang-v1_0) files from a pinned Hugging Face revision.
#   fetch-kokoro.sh <dest-dir> [--espeak-only]
# Writes <dest>/model.onnx, voices.bin, tokens.txt (unless --espeak-only) and
# <dest>/espeak-ng-data/ (355 files). Every file is checked against the size and
# hash Hugging Face reports for the pinned revision.
set -euo pipefail
REPO=csukuangfj/kokoro-multi-lang-v1_0
REV=f7b96bb6bef5c5da4d3aa4f4e0498fbbf62dc78b
DEST=${1:?usage: fetch-kokoro.sh <dest-dir> [--espeak-only]}
MODE=${2:-all}
API="https://huggingface.co/api/models/$REPO/tree/$REV"
BASE="https://huggingface.co/$REPO/resolve/$REV"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

list_files() {  # prints "size<TAB>kind<TAB>hash<TAB>url-path<TAB>path" per file (paths may contain spaces)
  curl -fsSL "$1" | /usr/bin/python3 -I -c '
import json, sys, urllib.parse
for e in json.load(sys.stdin):
    if e.get("type") != "file":
        continue
    lfs = e.get("lfs")
    kind, digest = ("sha256", lfs["oid"]) if lfs else ("gitsha1", e["oid"])
    print(e["size"], kind, digest, urllib.parse.quote(e["path"]), e["path"], sep="\t")'
}

verify() {  # verify <file> <size> <kind> <hash>
  local file=$1 size=$2 kind=$3 want=$4 got
  [[ $(stat -f %z "$file") == "$size" ]] || { echo "size mismatch: $file" >&2; return 1; }
  if [[ $kind == sha256 ]]; then
    got=$(shasum -a 256 "$file" | cut -d' ' -f1)
  else
    got=$( { printf 'blob %s\0' "$size"; cat "$file"; } | shasum -a 1 | cut -d' ' -f1)
  fi
  [[ $got == "$want" ]] || { echo "hash mismatch: $file" >&2; return 1; }
}

fetch() {  # fetch <path> <url-path> <size> <kind> <hash>
  mkdir -p "$WORK/$(dirname "$1")"
  curl -fsSL --retry 3 -o "$WORK/$1" "$BASE/$2"
  verify "$WORK/$1" "$3" "$4" "$5"
}

if [[ $MODE != --espeak-only ]]; then
  while IFS=$'\t' read -r size kind hash url path; do
    case $path in model.onnx|voices.bin|tokens.txt) fetch "$path" "$url" "$size" "$kind" "$hash" ;; esac
  done < <(list_files "$API")
fi
count=0
while IFS=$'\t' read -r size kind hash url path; do
  fetch "$path" "$url" "$size" "$kind" "$hash"
  count=$((count + 1))
done < <(list_files "$API/espeak-ng-data?recursive=true")
[[ $count -eq 355 ]] || { echo "expected 355 espeak-ng-data files, got $count" >&2; exit 1; }
for required in phontab phonindex phondata intonations; do
  [[ -f "$WORK/espeak-ng-data/$required" ]] || { echo "missing espeak-ng-data/$required" >&2; exit 1; }
done

mkdir -p "$DEST"
rm -rf "$DEST/espeak-ng-data"
mv "$WORK/espeak-ng-data" "$DEST/"
for f in model.onnx voices.bin tokens.txt; do
  [[ -f "$WORK/$f" ]] && mv "$WORK/$f" "$DEST/"
done
echo "Kokoro files ready in $DEST ($count espeak-ng-data files)"
