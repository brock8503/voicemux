#!/usr/bin/env bash
# Regenerates VoiceMuxApp/Resources/Acknowledgements.json from the license files of
# every third-party component that ships in the app binary.
#
# Sources:
#   * SwiftPM checkouts and binary artifacts under build/run/SourcePackages
#     (resolve packages first, e.g. by building the app once).
#   * The Ghostty fork checkout (LICENSE, vendored sources) and the Zig package
#     cache (tarballs are extracted into a temp dir, never executed).
#   * A few license texts that are not shipped in any local checkout are
#     downloaded from pinned upstream URLs (see the REMOTE_* variables).
#
# Usage: scripts/generate_acknowledgements.sh
# Env overrides: SPM_DIR, GHOSTTY_SRC, ZIG_CACHE, OUTPUT

set -euo pipefail

ROOT="$(CDPATH="" cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SPM_DIR="${SPM_DIR:-$ROOT/build/run/SourcePackages}"
GHOSTTY_SRC="${GHOSTTY_SRC:-$HOME/Development/remux-ghostty}"
ZIG_CACHE="${ZIG_CACHE:-$HOME/.cache/zig/p}"
OUTPUT="${OUTPUT:-$ROOT/VoiceMuxApp/Resources/Acknowledgements.json}"

CHECKOUTS="$SPM_DIR/checkouts"
ARTIFACTS="$SPM_DIR/artifacts"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voicemux-ack.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
ZIG_DIR="$WORK/zig"
TEXT_DIR="$WORK/text"
MANIFEST="$WORK/manifest.tsv"
mkdir -p "$ZIG_DIR" "$TEXT_DIR"
: >"$MANIFEST"

die() {
  echo "error: $*" >&2
  exit 1
}

# Pinned upstream sources for texts that are not present locally.
REMOTE_MPL2="https://raw.githubusercontent.com/vancluever/z2d/main/LICENSE"
REMOTE_UNICODE="https://raw.githubusercontent.com/jacobsandlund/uucode/main/licenses/LICENSE_unicode"
REMOTE_HOEHRMANN="https://raw.githubusercontent.com/jacobsandlund/uucode/main/licenses/LICENSE_Bjoern_Hoehrmann"
REMOTE_SIMDUTF_MIT="https://raw.githubusercontent.com/simdutf/simdutf/master/LICENSE-MIT"
REMOTE_DEARBINDINGS="https://raw.githubusercontent.com/dearimgui/dear_bindings/main/LICENSE.txt"
REMOTE_USHET="https://raw.githubusercontent.com/18sg/uSHET/master/LICENSE"
REMOTE_FIAT="https://raw.githubusercontent.com/mit-plv/fiat-crypto/master/LICENSE-MIT"
REMOTE_BORINGSSL="https://raw.githubusercontent.com/google/boringssl/main/LICENSE"

# new_text_file: prints the path of a fresh, empty text file. Safe to call from
# command substitutions (no shared counter).
new_text_file() {
  mktemp "$TEXT_DIR/text.XXXXXX"
}

# append_file DEST SRC: append SRC to DEST, separated by a blank line.
append_file() {
  local dest="$1" src="$2"
  [ -f "$src" ] || die "missing license file: $src"
  if [ -s "$dest" ]; then
    printf '\n' >>"$dest"
  fi
  cat "$src" >>"$dest"
}

# register NAME URL SPDX TEXTFILE
register() {
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >>"$MANIFEST"
}

# add NAME URL SPDX FILE...: license text is the concatenation of the files.
add() {
  local name="$1" url="$2" spdx="$3"
  shift 3
  local out f
  out="$(new_text_file)"
  for f in "$@"; do
    append_file "$out" "$f"
  done
  register "$name" "$url" "$spdx" "$out"
}

# fetch URL: download to the work dir and print the local path.
fetch() {
  local out
  out="$(new_text_file)"
  curl -fsSL --max-time 60 "$1" -o "$out" || die "download failed: $1"
  printf '%s\n' "$out"
}

# c_license FILE START_REGEX END_REGEX: extract the first C comment license
# block (inclusive of the matching lines) with comment decoration removed.
c_license() {
  local out
  out="$(new_text_file)"
  awk -v s="$2" -v e="$3" '
    !started && $0 ~ s { started = 1 }
    started { print }
    started && $0 ~ e { exit }
  ' "$1" | sed -E 's#^[[:space:]]*(/\*-?|\*/|\*)[[:space:]]?##' >"$out"
  [ -s "$out" ] || die "no license block found in $1"
  printf '%s\n' "$out"
}

# zig_pkg HASH: extract a Zig package tarball and print its directory.
zig_pkg() {
  local tarball="$ZIG_CACHE/$1.tar.gz" dir="$ZIG_DIR/$1"
  [ -f "$tarball" ] || die "zig package not in cache: $tarball"
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir"
    tar -xzf "$tarball" -C "$dir" --strip-components=1
  fi
  printf '%s\n' "$dir"
}

[ -d "$CHECKOUTS" ] || die "SwiftPM checkouts not found: $CHECKOUTS"
[ -d "$ARTIFACTS" ] || die "SwiftPM artifacts not found: $ARTIFACTS"
[ -d "$GHOSTTY_SRC" ] || die "Ghostty checkout not found: $GHOSTTY_SRC"
[ -d "$ZIG_CACHE" ] || die "Zig cache not found: $ZIG_CACHE"

###############################################################################
# VoiceMux and fonts
###############################################################################

add "Remux" "https://github.com/h3nock/remux" "MIT" "$ROOT/LICENSE"

add "tmux logo" "https://github.com/tmux/tmux" "ISC" "$ROOT/VoiceMuxApp/Resources/Licenses/tmux-logo.txt"

add "JetBrains Mono" "https://github.com/JetBrains/JetBrainsMono" "OFL-1.1" \
  "$ROOT/VoiceMuxApp/Resources/Fonts/OFL.txt"

###############################################################################
# SwiftPM packages
###############################################################################

add "BigInt" "https://github.com/attaswift/BigInt" "MIT" \
  "$CHECKOUTS/BigInt/LICENSE.md"

add "Citadel" "https://github.com/orlandos-nl/Citadel" "MIT" \
  "$CHECKOUTS/Citadel/LICENSE"

BCRYPT_SRC="$CHECKOUTS/Citadel/Sources/CCitadelBcrypt"
register "OpenBSD bcrypt (bundled in Citadel)" \
  "https://github.com/openbsd/src/blob/master/lib/libc/crypt/bcrypt.c" "ISC" \
  "$(c_license "$BCRYPT_SRC/bcrypt.c" 'Copyright' 'PERFORMANCE OF THIS SOFTWARE')"
register "OpenBSD Blowfish (bundled in Citadel)" \
  "https://github.com/openbsd/src/blob/master/lib/libc/crypt/blowfish.c" "BSD-4-Clause" \
  "$(c_license "$BCRYPT_SRC/blf.c" 'Copyright' 'SUCH DAMAGE')"

add "ElevenLabs Swift SDK" "https://github.com/elevenlabs/elevenlabs-swift-sdk" "MIT" \
  "$CHECKOUTS/elevenlabs-swift-sdk/LICENSE"

add "LiveKit Swift SDK" "https://github.com/livekit/client-sdk-swift" "Apache-2.0" \
  "$CHECKOUTS/client-sdk-swift/LICENSE" "$CHECKOUTS/client-sdk-swift/NOTICE"

add "nanopb (bundled in LiveKit Swift SDK)" "https://github.com/nanopb/nanopb" "Zlib" \
  "$CHECKOUTS/client-sdk-swift/Sources/CLiveKitProto/LICENSE-nanopb.txt"

add "LiveKit FFI" "https://github.com/livekit/livekit-ffi-xcframework" "Apache-2.0" \
  "$CHECKOUTS/livekit-ffi-xcframework/LICENSE"

add "LiveKit WebRTC xcframework" "https://github.com/livekit/webrtc-xcframework" "MIT" \
  "$CHECKOUTS/webrtc-xcframework/LICENSE"

add "WebRTC" "https://webrtc.org" "BSD-3-Clause" \
  "$ARTIFACTS/webrtc-xcframework/LiveKitWebRTC/LiveKitWebRTC.xcframework/LICENSE"

add "swift-asn1" "https://github.com/apple/swift-asn1" "Apache-2.0" \
  "$CHECKOUTS/swift-asn1/LICENSE.txt" "$CHECKOUTS/swift-asn1/NOTICE.txt"

add "swift-atomics" "https://github.com/apple/swift-atomics" "Apache-2.0" \
  "$CHECKOUTS/swift-atomics/LICENSE.txt"

add "swift-collections" "https://github.com/apple/swift-collections" "Apache-2.0" \
  "$CHECKOUTS/swift-collections/LICENSE.txt"

add "swift-crypto" "https://github.com/apple/swift-crypto" "Apache-2.0" \
  "$CHECKOUTS/swift-crypto/LICENSE.txt" "$CHECKOUTS/swift-crypto/NOTICE.txt"

add "BoringSSL (bundled in swift-crypto)" "https://boringssl.googlesource.com/boringssl" "Apache-2.0" \
  "$(fetch "$REMOTE_BORINGSSL")"

add "fiat-crypto (bundled in swift-crypto)" "https://github.com/mit-plv/fiat-crypto" "MIT" \
  "$(fetch "$REMOTE_FIAT")"

add "swift-log" "https://github.com/apple/swift-log" "Apache-2.0" \
  "$CHECKOUTS/swift-log/LICENSE.txt" "$CHECKOUTS/swift-log/NOTICE.txt"

add "swift-nio" "https://github.com/apple/swift-nio" "Apache-2.0" \
  "$CHECKOUTS/swift-nio/LICENSE.txt" "$CHECKOUTS/swift-nio/NOTICE.txt"

add "llhttp (bundled in swift-nio)" "https://github.com/nodejs/llhttp" "MIT" \
  "$CHECKOUTS/swift-nio/Sources/CNIOLLHTTP/LICENSE"

# The uSHET repository license file also covers jsmn; keep only the uSHET part.
USHET_FULL="$(fetch "$REMOTE_USHET")"
USHET_TEXT="$(new_text_file)"
awk '/^jsmn Library/ { exit } { print }' "$USHET_FULL" >"$USHET_TEXT"
register "uSHET cpp_magic.h (bundled in swift-nio)" "https://github.com/18sg/uSHET" "MIT" "$USHET_TEXT"

register "FreeBSD sha1 (bundled in swift-nio)" "https://github.com/freebsd/freebsd-src" "BSD-3-Clause" \
  "$(c_license "$CHECKOUTS/swift-nio/Sources/CNIOSHA1/c_nio_sha1.c" 'Copyright' 'SUCH DAMAGE')"

add "swift-nio-ssh" "https://github.com/apple/swift-nio-ssh" "Apache-2.0" \
  "$CHECKOUTS/swift-nio-ssh/LICENSE.txt"

add "swift-system" "https://github.com/apple/swift-system" "Apache-2.0" \
  "$CHECKOUTS/swift-system/LICENSE.txt"

###############################################################################
# GhosttyKit (static library built from the Ghostty fork)
###############################################################################

add "Ghostty" "https://ghostty.org" "MIT" "$GHOSTTY_SRC/LICENSE"

# Zig packages (tarball hashes come from the fork's build.zig.zon files).
add "libxev" "https://github.com/mitchellh/libxev" "MIT" \
  "$(zig_pkg libxev-0.0.0-86vtcwIRFADbH4hk-EjROXxlrKIRPQdA41XiTSytYO-F)/LICENSE"

UUCODE_DIR="$(zig_pkg uucode-0.2.0-ZZjBPuuFVgC8YZ8eld4fOKsZANLIhTFMzULQxhkLi1C7)"
add "uucode" "https://github.com/jacobsandlund/uucode" "MIT" "$UUCODE_DIR/LICENSE.md"
add "Unicode Character Database (used by uucode)" "https://www.unicode.org/license.txt" "Unicode-3.0" \
  "$(fetch "$REMOTE_UNICODE")"
add "Bjoern Hoehrmann UTF-8 decoder (used by uucode)" "https://bjoern.hoehrmann.de/utf-8/decoder/dfa/" "MIT" \
  "$(fetch "$REMOTE_HOEHRMANN")"

# z2d ships no license file in its package tarball; the SPDX header in every
# source file says MPL-2.0 and the upstream repository carries the text.
zig_pkg z2d-0.12.1-j5P_Hsw8EQAKyZTQICCQnAH2xYkLDW8k9uefbsYdfPZ- >/dev/null
add "z2d" "https://github.com/vancluever/z2d" "MPL-2.0" "$(fetch "$REMOTE_MPL2")"

add "zig-objc" "https://github.com/mitchellh/zig-objc" "MIT" \
  "$(zig_pkg zig_objc-0.0.0-Ir_Sp9gsAQCPAJc0oF5xoWePHWP6Y6tCphDeyNUThJoi)/LICENSE"

# C/C++ packages (pkg/*/build.zig.zon in the fork).
add "zlib" "https://zlib.net" "Zlib" \
  "$(zig_pkg N-V-__8AAB0eQwD-0MdOEBmz7intriBReIsIDNlukNVoNu6o)/LICENSE"

add "libpng" "http://www.libpng.org/pub/png/libpng.html" "libpng-2.0" \
  "$(zig_pkg N-V-__8AAJrvXQCqAT8Mg9o_tk6m0yf5Fz-gCNEOKLyTSerD)/LICENSE"

add "FreeType" "https://freetype.org" "FTL" \
  "$(zig_pkg N-V-__8AAKLKpwC4H27Ps_0iL3bPkQb-z6ZVSrB-x_3EEkub)/docs/FTL.TXT"

add "Oniguruma" "https://github.com/kkos/oniguruma" "BSD-2-Clause" \
  "$(zig_pkg N-V-__8AAHjwMQDBXnLq3Q2QhaivE0kE2aD138vtX2Bq1g7c)/COPYING"

add "Highway" "https://github.com/google/highway" "BSD-3-Clause" \
  "$(zig_pkg N-V-__8AAGmZhABbsPJLfbqrh6JTHsXhY6qCaLAQyx25e0XE)/LICENSE-BSD3"

add "Wuffs" "https://github.com/google/wuffs" "MIT" \
  "$(zig_pkg N-V-__8AAP5JWgCGP_AD0teWpa4krRvE9VPZzvviGdbmN4jI)/LICENSE-MIT"

add "simdutf" "https://github.com/simdutf/simdutf" "MIT" "$(fetch "$REMOTE_SIMDUTF_MIT")"

add "Dear ImGui" "https://github.com/ocornut/imgui" "MIT" \
  "$(zig_pkg N-V-__8AAEbOfQBnvcFcCX2W5z7tDaN8vaNZGamEQtNOe0UI)/LICENSE.txt"

add "Dear Bindings" "https://github.com/dearimgui/dear_bindings" "MIT" \
  "$(fetch "$REMOTE_DEARBINDINGS")"

add "glslang" "https://github.com/KhronosGroup/glslang" "BSD-3-Clause AND BSD-2-Clause AND MIT AND Apache-2.0" \
  "$(zig_pkg N-V-__8AABzkUgISeKGgXAzgtutgJsZc0-kkeqBBscJgMkvy)/LICENSE.txt"

add "SPIRV-Cross" "https://github.com/KhronosGroup/SPIRV-Cross" "Apache-2.0" \
  "$(zig_pkg N-V-__8AANb6pwD7O1WG6L5nvD_rNMvnSc9Cpg1ijSlTYywv)/LICENSE"


# stb_image and stb_image_resize (vendored in the fork's src/stb). Use the MIT
# alternative of the dual MIT / public domain notice at the end of the header.
STB_TEXT="$(new_text_file)"
awk '/^ALTERNATIVE A/ { started = 1; next } /^ALTERNATIVE B/ { exit } started { print }' \
  "$GHOSTTY_SRC/src/stb/stb_image.h" >"$STB_TEXT"
[ -s "$STB_TEXT" ] || die "no MIT notice found in stb_image.h"
register "stb_image / stb_image_resize" "https://github.com/nothings/stb" "MIT" "$STB_TEXT"

# Symbols Nerd Font is embedded by Ghostty; JetBrains Mono (also embedded) is
# covered by the OFL entry above.
add "Symbols Nerd Font" "https://github.com/ryanoasis/nerd-fonts" "MIT" \
  "$(zig_pkg N-V-__8AAMVLTABmYkLqhZPLXnMl-KyN38R8UVYqGrxqO26s)/LICENSE"

###############################################################################
# Emit JSON
###############################################################################

mkdir -p "$(dirname "$OUTPUT")"
python3 -I - "$MANIFEST" "$OUTPUT" <<'PY'
import json
import sys

manifest, output = sys.argv[1], sys.argv[2]
items = []
with open(manifest, encoding="utf-8") as fh:
    for line in fh:
        name, url, spdx, path = line.rstrip("\n").split("\t")
        with open(path, encoding="utf-8") as text_fh:
            text = text_fh.read().strip("\n") + "\n"
        items.append({"name": name, "url": url, "license": spdx, "text": text})

items.sort(key=lambda item: item["name"].lower())
with open(output, "w", encoding="utf-8") as out:
    json.dump(items, out, indent=2, ensure_ascii=False)
    out.write("\n")
print("wrote %d entries to %s" % (len(items), output))
PY
