#!/usr/bin/env bash
# Fetches Kokoro (kokoro-multi-lang-v1_0) files from a pinned Hugging Face revision.
#   fetch-kokoro.sh <dest-dir> [--espeak-only]
# Writes <dest>/model.onnx, voices.bin, tokens.txt (unless --espeak-only) and
# <dest>/espeak-ng-data/ (355 files). Every file is checked against the size and
# hash Hugging Face reports for the pinned revision. The model files are also
# checked against the sizes and SHA-256s the app pins in ModelCatalog
# (TranslatorEngines/Sources/ModelStore/ModelFile.swift); a test keeps the two in step.
set -euo pipefail
REPO=csukuangfj/kokoro-multi-lang-v1_0
REV=f7b96bb6bef5c5da4d3aa4f4e0498fbbf62dc78b
MODEL_FILES=(  # name, size and SHA-256, as in ModelCatalog.kokoro
  "model.onnx 325560556 b40f62b166ac8164b0627ef48a0b358eda0985e272fb03ef5252e7206305da11"
  "voices.bin 28200960 1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29"
  "tokens.txt 687 6ebb6bb288f20f3ae8d004d3c2ca27697da27c037d75e81a60e2a6a663f95425"
)

usage() { echo "usage: fetch-kokoro.sh <dest-dir> [--espeak-only]" >&2; exit 2; }
case $# in
  1) ESPEAK_ONLY=false ;;
  2) [[ $2 == --espeak-only ]] || usage; ESPEAK_ONLY=true ;;
  *) usage ;;
esac
# An empty destination, or one that looks like an option (--help, or --espeak-only
# with the folder forgotten), would download everything and then fail to make it.
# Name such a folder ./-dir.
[[ -n $1 && $1 != -* ]] || usage
DEST=$1
API="https://huggingface.co/api/models/$REPO/tree/$REV"
BASE="https://huggingface.co/$REPO/resolve/$REV"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/listings"
# --retry alone doesn't retry a reset connection; --retry-all-errors does.
CURL=(curl -fsSL --retry 5 --retry-all-errors)

# list_files <api-url> <name>: writes $WORK/listings/<name>.tsv, one
# "size<TAB>kind<TAB>hash<TAB>url-path<TAB>path" line per file (paths may contain
# spaces). It downloads the listing to a file first, in this shell, so a failed
# download or parse stops the script; a pipe into `while read` would hide it.
list_files() {
  "${CURL[@]}" -o "$WORK/listings/$2.json" "$1"
  /usr/bin/python3 -I -c '
import json, sys, urllib.parse
for e in json.load(open(sys.argv[1])):
    if e.get("type") != "file":
        continue
    lfs = e.get("lfs")
    kind, digest = ("sha256", lfs["oid"]) if lfs else ("gitsha1", e["oid"])
    print(e["size"], kind, digest, urllib.parse.quote(e["path"]), e["path"], sep="\t")' \
    "$WORK/listings/$2.json" > "$WORK/listings/$2.tsv"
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
  "${CURL[@]}" -o "$WORK/$1" "$BASE/$2"
  verify "$WORK/$1" "$3" "$4" "$5"
}

if ! $ESPEAK_ONLY; then
  list_files "$API" model
  while IFS=$'\t' read -r size kind hash url path; do
    case $path in model.onnx|voices.bin|tokens.txt) fetch "$path" "$url" "$size" "$kind" "$hash" ;; esac
  done < "$WORK/listings/model.tsv"
  for entry in "${MODEL_FILES[@]}"; do
    read -r name size sha256 <<< "$entry"
    [[ -f "$WORK/$name" ]] || { echo "missing $name: it isn't in the listing for $REV" >&2; exit 1; }
    verify "$WORK/$name" "$size" sha256 "$sha256"
  done
fi

list_files "$API/espeak-ng-data?recursive=true" espeak
count=0
while IFS=$'\t' read -r size kind hash url path; do
  fetch "$path" "$url" "$size" "$kind" "$hash"
  count=$((count + 1))
done < "$WORK/listings/espeak.tsv"
[[ $count -eq 355 ]] || { echo "expected 355 espeak-ng-data files, got $count" >&2; exit 1; }
for required in phontab phonindex phondata intonations; do
  [[ -f "$WORK/espeak-ng-data/$required" ]] || { echo "missing espeak-ng-data/$required" >&2; exit 1; }
done

mkdir -p "$DEST"
rm -rf "$DEST/espeak-ng-data"
mv "$WORK/espeak-ng-data" "$DEST/"
if ! $ESPEAK_ONLY; then
  for entry in "${MODEL_FILES[@]}"; do
    mv "$WORK/${entry%% *}" "$DEST/"
  done
fi
echo "Kokoro files ready in $DEST ($count espeak-ng-data files)"
