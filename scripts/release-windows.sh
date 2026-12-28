#!/usr/bin/env bash
# Builds and publishes the Windows ffmpeg the apps download when a video
# needs converting (README.md, "Windows").
#
#   scripts/release-windows.sh build [-j N]   # Linux x86_64: out/win-<key>/
#   scripts/release-windows.sh publish        # a GitHub release win-<key> with out/win-<key>/*
#
# out/win-<key>/ holds
#   ffmpeg-<key>-win-x64.zip, ffmpeg-<key>-win-arm64.zip   the products
#   actnow-ffmpeg-windows-source-<key>.tar                  the LGPL corresponding source
#   SHA256SUMS
# The release's tag is win-<key>; the URLs are stable:
#   https://github.com/hehehai/actnow-ffmpeg/releases/download/win-<key>/ffmpeg-<key>-win-<arch>.zip
# and the ActNow mirror serves them at the same path under
# https://mirror.actnow.dev/github once pinned there (actnow-www
# apps/mirror/src/config.ts, PINNED).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO=hehehai/actnow-ffmpeg
BUILD="$ROOT/scripts/build-ffmpeg-windows.sh"
KEY="$("$BUILD" hash)"
TAG="win-$KEY"
OUT="$ROOT/out/$TAG"

step="${1:-}"
shift || true
case "$step" in
  build)
    jobs=(-j "${JOBS:-4}")
    while (($#)); do
      case "$1" in
        -j) jobs=(-j "$2"); shift 2 ;;
        *) echo "release-windows.sh build: unknown argument $1" >&2; exit 2 ;;
      esac
    done
    product="$ROOT/.cache/ffmpeg-win/$KEY"
    if [[ ! -f "$product/ffmpeg-$KEY-win-x64.zip" || ! -f "$product/ffmpeg-$KEY-win-arm64.zip" ]]; then
      "$BUILD" build "${jobs[@]}" --out "$product"
    fi
    rm -rf "$OUT" && mkdir -p "$OUT"
    cp "$product"/ffmpeg-"$KEY"-win-*.zip "$OUT/"
    "$BUILD" source "$OUT/actnow-ffmpeg-windows-source-$KEY.tar"
    (cd "$OUT" && sha256sum ./* | sed 's| \./| |' >SHA256SUMS)
    cat "$OUT/SHA256SUMS"
    ;;
  publish)
    [[ -f "$OUT/SHA256SUMS" ]] || { echo "no out/$TAG: run scripts/release-windows.sh build first" >&2; exit 1; }
    (cd "$OUT" && sha256sum -c SHA256SUMS)
    notes="$(mktemp)"
    {
      echo "The family's LGPL ffmpeg $(sed -n 's/^FFMPEG_VERSION=//p' "$BUILD") for Windows (x64, arm64), build \`$KEY\` (scripts/build-ffmpeg-windows.sh at $(git -C "$ROOT" rev-parse --short HEAD)): what the apps download when a video needs converting."
      echo
      echo '```'
      cat "$OUT/SHA256SUMS"
      echo '```'
      echo
      echo "- \`ffmpeg-$KEY-win-<arch>.zip\`: ffmpeg.exe, ffprobe.exe and the av*/sw* DLLs they load (FFmpeg's own decoders, demuxers and parsers; H.264 by Media Foundation, AAC; zlib linked in), licenses/, manifest.json (the configure line, the toolchain, each file's SHA-256). Not signed."
      echo "- \`actnow-ffmpeg-windows-source-$KEY.tar\`: the corresponding source (LGPL-2.1-or-later): FFmpeg's and zlib's archives unchanged, the build script, a README."
    } >"$notes"
    if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
      gh release upload "$TAG" --repo "$REPO" --clobber "$OUT"/*
      gh release edit "$TAG" --repo "$REPO" --notes-file "$notes"
    else
      gh release create "$TAG" --repo "$REPO" --target "$(git -C "$ROOT" rev-parse HEAD)" --title "ffmpeg for Windows $KEY" --latest=false --notes-file "$notes" "$OUT"/*
    fi
    rm -f "$notes"
    cat "$OUT/SHA256SUMS"
    ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'
    exit 2
    ;;
esac
