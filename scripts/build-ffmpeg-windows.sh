#!/usr/bin/env bash
# Builds the ffmpeg and ffprobe the ActNow apps download on Windows when a
# video or a sound needs converting (Refto: an AVI, an H.264 MKV, an HEVC
# this PC cannot decode): LGPL-2.1-or-later, x64 and arm64, cross-built on
# Linux with llvm-mingw, as small ffmpeg.exe/ffprobe.exe and the
# av*/sw* DLLs they load (relinkable: the plainest way to meet the LGPL).
# No external libraries but zlib (PNG, compressed Matroska tracks; linked
# into the DLLs statically): every decoder, demuxer and parser is ffmpeg's
# own; H.264 is encoded by Windows's Media Foundation (h264_mf: the
# graphics card's encoder, else Microsoft's software one), AAC by
# ffmpeg's. No x264/x265, no GPL or nonfree parts: the build fails if any
# shows.
#
# Every input is pinned below by SHA-256 (ffmpeg's and zlib's sources,
# nasm's source, the llvm-mingw toolchain). `hash` prints the key of the build: the
# SHA-256 of this file's code (comment and blank lines left out), so any
# change to versions, flags or steps makes a new key; the release's tag
# is win-<key>.
#
#   scripts/build-ffmpeg-windows.sh fetch          # download and check the inputs
#   scripts/build-ffmpeg-windows.sh hash           # print the build's key
#   scripts/build-ffmpeg-windows.sh source FILE    # the corresponding source as a tarball
#   scripts/build-ffmpeg-windows.sh [build] [opts] # build both (Linux x86_64)
#
# Options:
#   -j N          parallel jobs (default $JOBS, else 4)
#   --out DIR     the products (default .cache/ffmpeg-win/<key>)
#   --work DIR    unpacked sources, toolchain, logs (default .cache/ffmpeg-win-build)
#   --src DIR     the downloaded archives (default .cache/ffmpeg-src)
#   --arch A      x64, arm64 or both (default)
#
# The products (--out): ffmpeg-<key>-win-<arch>.zip, each holding
#   ffmpeg.exe, ffprobe.exe, avcodec-N.dll, avformat-N.dll, avfilter-N.dll,
#   avdevice-N.dll (the lavfi input only),
#   avutil-N.dll, swscale-N.dll, swresample-N.dll (flat: Windows finds the
#   DLLs beside the executable), licenses/, manifest.json (the key, the
#   sources, the configure line, the toolchain, each file's SHA-256).
# Checked: each file is PE for its machine, imports only Windows's own DLLs
# (the UCRT, kernel32, Media Foundation…) and the av*/sw* beside it, the
# configuration has no --enable-gpl/--enable-nonfree/--enable-version3,
# and the encoders, muxers and filters the apps use are there. They are
# not signed; an app that ships them signs them itself.
#
# Downloads use $https_proxy if set.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

# ---- pins ----------------------------------------------------------------
FFMPEG_VERSION=8.1.3
# name version url sha256 licence
SOURCES=(
  "ffmpeg $FFMPEG_VERSION https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz 7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3 LGPL-2.1-or-later"
  "zlib 1.3.1 https://zlib.net/fossils/zlib-1.3.1.tar.gz 9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23 Zlib"
)
# Build tools (not part of the products).
TOOL_SOURCES=(
  "nasm 2.16.03 https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/nasm-2.16.03.tar.xz 1412a1c760bbd05db026b6c0d1657affd6631cd0a63cddb6f73cc6d4aa616148 BSD-2-Clause"
  "llvm-mingw 20261215 https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-ubuntu-22.04-x86_64.tar.xz 7f4e94c4c3a22644d55d161c15c3c0cb4aae2373a83af87e460bb8c0af7058be Apache-2.0-WITH-LLVM-exception"
)

COMMON=(
  --disable-gpl --disable-nonfree --disable-version3 --disable-debug --disable-doc
  --disable-ffplay --enable-runtime-cpudetect
  --enable-mediafoundation --enable-d3d11va --enable-dxva2
  --disable-network --disable-devices --disable-sdl2 --disable-schannel
  --disable-lzma --disable-bzlib --disable-iconv --enable-zlib
  --disable-autodetect --enable-w32threads
  --disable-static --enable-shared
  --target-os=mingw32 --enable-cross-compile
)
# Every decoder, demuxer, parser and bitstream filter (open anything); only
# the encoders, muxers, filters and protocols the apps use on Windows
# (the macOS build's set without VideoToolbox/AudioToolbox and the
# external libraries; h264_mf for H.264). Not boxblur: it is GPL.
# shellcheck disable=SC2054 # the commas are configure's
SLIM=(
  --disable-encoders --disable-muxers --disable-filters --disable-protocols
  --enable-protocol=file,pipe,concat,fd
  --enable-indev=lavfi
  --enable-encoder=h264_mf,aac,flac,alac,pcm_s16le,pcm_s24le,pcm_f32le,png,mjpeg,gif,rawvideo,movtext,srt,subrip,webvtt,ass,ssa,wrapped_avframe
  --enable-muxer=mp4,mov,ipod,matroska,webm,adts,flac,ogg,wav,pcm_s16le,pcm_f32le,rawvideo,gif,image2,image2pipe,srt,webvtt,ass,null,segment,framemd5,md5,ffmetadata
  --enable-filter=aresample,aformat,anull,null,format,scale,crop,pad,fps,setpts,asetpts,trim,atrim,split,asplit,overlay,gblur,drawbox,tonemap,hwdownload,hwupload,colorspace,transpose,hflip,vflip,amix,amerge,pan,volume,loudnorm,ebur128,silencedetect,atempo,concat,ssim,psnr,showwavespic,thumbnail,select,setsar,setdar,copy,apad,color,nullsrc,anullsrc,sine,testsrc2,adelay,afade,fade,tpad,setparams,sidechaincompress,alimiter,volumedetect,showinfo,premultiply,palettegen,paletteuse
)

# ---- options -------------------------------------------------------------
step=build
JOBS="${JOBS:-4}"
OUT="" WORK="" SRC="" ARCHES=(x64 arm64)
while (($#)); do
  case "$1" in
    fetch | hash | build) step="$1"; shift ;;
    source) step=source; source_out="${2:?source wants the tarball to write}"; shift 2 ;;
    -j) JOBS="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    --src) SRC="$2"; shift 2 ;;
    --arch) case "$2" in x64 | arm64) ARCHES=("$2") ;; both) ARCHES=(x64 arm64) ;; *) echo "--arch: x64, arm64 or both" >&2; exit 2 ;; esac; shift 2 ;;
    -h | --help) sed -n '2,/^set -euo/p' "$SELF" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-ffmpeg-windows.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "-j wants a number, not $JOBS" >&2; exit 2; }

sha256() { sha256sum "$1" | cut -d' ' -f1; }
key() {
  local h
  h="$(awk '/^if \[\[ \$step == source \]\]; then$/ { skip = 1 }
            skip { if ($0 == "fi") skip = 0; next }
            /^[[:space:]]*(#|$)/ { next }
            { print }' "$SELF" | sha256sum | cut -c1-16)"
  echo "lgpl-shared-$h"
}
KEY="$(key)"
if [[ $step == hash ]]; then
  echo "$KEY"
  exit 0
fi

SRC="${SRC:-$ROOT/.cache/ffmpeg-src}"
WORK="${WORK:-$ROOT/.cache/ffmpeg-win-build}"
OUT="${OUT:-$ROOT/.cache/ffmpeg-win/$KEY}"
mkdir -p "$SRC"

archive() { # archive name: the checked archive of a pinned input
  local entry n v u
  for entry in "${SOURCES[@]}" "${TOOL_SOURCES[@]}"; do
    read -r n v u _ <<<"$entry"
    [[ $n == "$1" ]] && { echo "$SRC/$n-$v.${u##*.tar.}" | sed 's/\.\([gx]z\)$/.tar.\1/'; return; }
  done
  echo "no input $1" >&2
  exit 1
}
fetch_one() {
  local name version url sum file got
  read -r name version url sum _ <<<"$1"
  file="$(archive "$name")"
  [[ -f $file && "$(sha256 "$file")" == "$sum" ]] && return
  echo "downloading $name $version"
  curl -fsSL --retry 5 --retry-delay 3 --connect-timeout 20 -o "$file.part" "$url"
  got="$(sha256 "$file.part")"
  if [[ "$got" != "$sum" ]]; then
    rm -f "$file.part"
    echo "$name $version: checksum mismatch (got $got, want $sum, from $url)" >&2
    exit 1
  fi
  mv -f "$file.part" "$file"
}
for entry in "${SOURCES[@]}" "${TOOL_SOURCES[@]}"; do fetch_one "$entry"; done
[[ $step == fetch ]] && exit 0

if [[ $step == source ]]; then
  # The corresponding source: ffmpeg's and zlib's archives as published,
  # this script (the configure line and steps), a README.
  t="$(mktemp -d)"
  trap 'rm -rf "$t"' EXIT
  d="$t/actnow-ffmpeg-windows-source-$KEY"
  mkdir -p "$d"
  cp "$(archive ffmpeg)" "$(archive zlib)" "$d/"
  cp "$SELF" "$d/build-ffmpeg-windows.sh"
  cat >"$d/README.txt" <<EOF
The corresponding source of the ActNow apps' Windows ffmpeg build $KEY
(LGPL-2.1-or-later): FFmpeg $FFMPEG_VERSION as published by ffmpeg.org and
zlib 1.3.1 as published by zlib.net (both unchanged), and the script that configures and builds it with
llvm-mingw 20261215 (pinned with its SHA-256 in the script):

  build-ffmpeg-windows.sh build --src <the directory of this file>

https://github.com/hehehai/actnow-ffmpeg
EOF
  tar -C "$t" -cf "$source_out" "$(basename "$d")"
  echo "$source_out"
  exit 0
fi

[[ "$(uname -s)/$(uname -m)" == Linux/x86_64 ]] || { echo "build on Linux x86_64 (llvm-mingw's Linux toolchain)" >&2; exit 1; }
LOGS="$WORK/logs"
mkdir -p "$WORK" "$LOGS"
unpack() { # unpack name: WORK/<name> fresh
  rm -rf "${WORK:?}/$1"
  mkdir -p "$WORK/$1"
  tar -C "$WORK/$1" --strip-components=1 -xf "$(archive "$1")"
}
timed() { # timed name cmd…: logged to LOGS/<name>.log
  local name="$1" t0=$SECONDS
  shift
  echo "== $name"
  if ! "$@" >"$LOGS/$name.log" 2>&1; then
    tail -40 "$LOGS/$name.log" >&2
    echo "$name failed (log: $LOGS/$name.log)" >&2
    exit 1
  fi
  echo "   $((SECONDS - t0)) s"
}

# The toolchain and nasm (x86 assembly).
TC="$WORK/llvm-mingw"
[[ -x "$TC/bin/clang" ]] || unpack llvm-mingw
if [[ ! -x "$WORK/tools/bin/nasm" ]]; then
  unpack nasm
  timed nasm bash -c "cd '$WORK/nasm' && ./configure --prefix='$WORK/tools' && make -j$JOBS && make install"
fi
export PATH="$TC/bin:$WORK/tools/bin:$PATH"

fail() { echo "check failed: $*" >&2; exit 1; }
mkdir -p "$OUT"
for arch in "${ARCHES[@]}"; do
  case "$arch" in
    x64) triple=x86_64-w64-mingw32 farch=x86_64 machine="x86-64" ;;
    arm64) triple=aarch64-w64-mingw32 farch=aarch64 machine="ARM64" ;;
  esac
  config=("${COMMON[@]}" "${SLIM[@]}" "--arch=$farch" "--cross-prefix=$triple-" "--cc=$triple-clang" "--cxx=$triple-clang++" "--ld=$triple-clang" "--strip=llvm-strip" "--nm=llvm-nm" "--ar=llvm-ar" "--ranlib=llvm-ranlib")
  # zlib, static, for ffmpeg's DLLs.
  Z="$WORK/zlib-$arch"
  rm -rf "$Z" && mkdir -p "$Z/src"
  tar -C "$Z/src" --strip-components=1 -xf "$(archive zlib)"
  timed "zlib-$arch" bash -c "cd '$Z/src' && make -f win32/Makefile.gcc -j$JOBS PREFIX=$triple- CC=$triple-clang AR=llvm-ar RC=$triple-windres libz.a && mkdir -p '$Z/include' '$Z/lib' && cp zlib.h zconf.h '$Z/include/' && cp libz.a '$Z/lib/'"
  config+=("--extra-cflags=-I$Z/include" "--extra-ldflags=-L$Z/lib")
  B="$WORK/ffmpeg-$arch"
  rm -rf "$B" && mkdir -p "$B"
  tar -C "$B" --strip-components=1 -xf "$(archive ffmpeg)"
  PREFIX="$WORK/prefix-$arch"
  rm -rf "$PREFIX"
  timed "ffmpeg-$arch-configure" bash -c "cd '$B' && ./configure --prefix='$PREFIX' $(printf '%q ' "${config[@]}")"
  cp "$B/ffbuild/config.log" "$LOGS/ffmpeg-$arch-config.log"
  timed "ffmpeg-$arch-make" bash -c "cd '$B' && make -j$JOBS && make install"

  stage="$WORK/stage-$arch"
  rm -rf "$stage" && mkdir -p "$stage/licenses"
  cp "$PREFIX/bin/ffmpeg.exe" "$PREFIX/bin/ffprobe.exe" "$PREFIX"/bin/*.dll "$stage/"
  for f in LICENSE.md COPYING.LGPLv2.1; do cp "$B/$f" "$stage/licenses/ffmpeg-$f.txt"; done
  cp "$Z/src/LICENSE" "$stage/licenses/zlib-LICENSE.txt"
  for f in "$stage"/*.exe "$stage"/*.dll; do llvm-strip --strip-unneeded "$f"; done

  # Checks.
  for f in "$stage"/*.exe "$stage"/*.dll; do
    head="$(llvm-objdump -f "$f")"
    grep -qi "file format coff-$machine\|file format pe.*$machine\|architecture: $farch" <<<"$head" || fail "$(basename "$f") is not $arch: $head"
    while read -r dll; do
      dll="${dll,,}"
      case "$dll" in
        av*.dll | sw*.dll) [[ -f "$stage/$dll" ]] || fail "$(basename "$f") imports $dll, which is not beside it" ;;
        api-ms-win-*.dll | kernel32.dll | user32.dll | gdi32.dll | advapi32.dll | ole32.dll | oleaut32.dll | shell32.dll | bcrypt.dll | mfplat.dll | mf.dll | mfuuid.dll | strmiids.dll | ws2_32.dll | psapi.dll | shlwapi.dll | dxgi.dll | d3d11.dll | ucrtbase.dll) ;;
        *) fail "$(basename "$f") imports $dll (only Windows's DLLs and av*/sw*)" ;;
      esac
    done < <(llvm-objdump -p "$f" | sed -n 's/^ *DLL Name: //p')
  done
  buildconf="$(grep -h 'FFMPEG_CONFIGURATION' "$B/config.h")"
  grep -qE -- '--enable-(gpl|nonfree|version3)' <<<"$buildconf" && fail "the configuration enables GPL, version3 or nonfree parts"
  grep -q '^#define CONFIG_GPL 0' "$B/config.h" || fail "CONFIG_GPL is not 0"
  grep -q '^#define CONFIG_NONFREE 0' "$B/config.h" || fail "CONFIG_NONFREE is not 0"
  for need in H264_MF_ENCODER AAC_ENCODER MOVTEXT_ENCODER PNG_ENCODER MJPEG_ENCODER GIF_ENCODER H264_DECODER HEVC_DECODER MPEG4_DECODER VP9_DECODER AV1_DECODER AC3_DECODER \
    ZLIB MP4_MUXER MATROSKA_MUXER IMAGE2PIPE_MUXER AVI_DEMUXER MATROSKA_DEMUXER SCALE_FILTER OVERLAY_FILTER PALETTEGEN_FILTER TONEMAP_FILTER; do
    grep -qh "^#define CONFIG_$need 1" "$B/config.h" "$B/config_components.h" || fail "no $need"
  done

  # The manifest: the key, the inputs, the configure line, each file's SHA-256.
  python3 -I - "$stage" "$KEY" "$arch" "$FFMPEG_VERSION" "$(clang --version | head -1)" "${config[@]}" <<'PY'
import hashlib, json, os, sys, time
stage, key, arch, version, toolchain, *config = sys.argv[1:]
files = {}
for root, _, names in os.walk(stage):
    for n in sorted(names):
        p = os.path.join(root, n)
        files[os.path.relpath(p, stage).replace(os.sep, "/")] = hashlib.sha256(open(p, "rb").read()).hexdigest()
json.dump({"key": key, "arch": arch, "ffmpeg": version, "licence": "LGPL-2.1-or-later",
           "built": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "toolchain": toolchain,
           "configure": config, "files": dict(sorted(files.items()))},
          open(os.path.join(stage, "manifest.json"), "w"), indent=2)
PY
  # A zip with fixed times and order (the same input makes the same bytes
  # but for manifest.json's "built").
  zipf="$OUT/ffmpeg-$KEY-win-$arch.zip"
  python3 -I - "$stage" "$zipf" <<'PY'
import os, sys, zipfile
stage, out = sys.argv[1:]
names = []
for root, _, files in os.walk(stage):
    for n in files:
        names.append(os.path.relpath(os.path.join(root, n), stage).replace(os.sep, "/"))
with zipfile.ZipFile(out + ".part", "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for n in sorted(names):
        zi = zipfile.ZipInfo(n, (2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = 0o644 << 16
        z.writestr(zi, open(os.path.join(stage, n), "rb").read(), compresslevel=9)
os.replace(out + ".part", out)
PY
  echo "$arch: $zipf $(stat -c %s "$zipf") bytes, sha256 $(sha256 "$zipf")"
done
