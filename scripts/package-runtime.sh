#!/bin/zsh
# Package the ARM64 Wine 12 + FEX + Mullion/DXMT runtime into a portable, slimmed,
# signed .tar.xz archive and generate components.json (RuntimeManifest schema).
#
# Usage:
#   zsh scripts/package-runtime.sh [output-dir] [version]
#
# Environment overrides:
#   BLACKWINE_RUNTIME           Source runtime directory (default: $BW_RUNTIME)
#   BLACKWINE_SIGN_IDENTITY     Developer ID Application identity (auto-detected if omitted)
#   BLACKWINE_ADHOC_SIGN=1      Force ad-hoc signing (for local development only)
#   BLACKWINE_LOADER_PROFILE    Provisioning profile for io.blackwine.loader
#   BLACKWINE_RELEASE_BASE_URL  Base URL for download links in components.json
#   BLACKWINE_SKIP_WINE_SMOKE=1 Skip `bin/wine --version` smoke check (not recommended)
set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n '2,15p' "$0"
  exit 0
fi

REPO_ROOT="${${(%):-%x}:A:h:h}"
source "$REPO_ROOT/scripts/env.sh"
source "$REPO_ROOT/sources.lock"

WINE_COMMIT="$(bw_resolve_tag_sha wine "$WINE_TAG" || print -r -- "$WINE_TAG")"
FEX_COMMIT="$(bw_resolve_tag_sha fex "$FEX_TAG" || print -r -- "$FEX_TAG")"
MULLION_COMMIT="$(bw_resolve_tag_sha mullion "$MULLION_TAG" || print -r -- "$MULLION_TAG")"
ALLOY_COMMIT="$(bw_resolve_tag_sha alloy "$ALLOY_TAG" || print -r -- "$ALLOY_TAG")"

OUT_DIR="${1:-$REPO_ROOT/dist/runtime}"
DEFAULT_VERSION="$(date -u +%Y.%m.%d)-${MULLION_TAG}"
VERSION="${2:-${BLACKWINE_RUNTIME_VERSION:-$DEFAULT_VERSION}}"

case "$VERSION" in
  ""|*[!A-Za-z0-9._+-]*)
    echo "error: invalid runtime version '$VERSION' (allowed: A-Za-z0-9._+-)" >&2
    exit 2
    ;;
esac

RUNTIME_SRC="${BLACKWINE_RUNTIME:-$BW_RUNTIME}"
if [[ ! -d "$RUNTIME_SRC" ]]; then
  echo "error: runtime directory not found at $RUNTIME_SRC" >&2
  exit 1
fi

if [[ ! -x "$RUNTIME_SRC/bin/wine" && \
      ! -x "$RUNTIME_SRC/lib/wine/aarch64-unix/wine" && \
      ! -x "$RUNTIME_SRC/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" ]]; then
  echo "error: no Wine ARM64 loader found inside $RUNTIME_SRC" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
OUT_DIR="${OUT_DIR:A}"

STAGE="/tmp/bw-runtime-stage-$$"
ENT_PLIST="/tmp/bw-loader-entitlements-$$.plist"
cleanup() {
  rm -rf "$STAGE" "$ENT_PLIST"
}
trap cleanup EXIT

echo "==> Staging runtime from $RUNTIME_SRC into $STAGE..."
rm -rf "$STAGE"
ditto "$RUNTIME_SRC" "$STAGE"

UNIX_DIR="$STAGE/lib/wine/aarch64-unix"
if [[ ! -d "$UNIX_DIR" ]]; then
  echo "error: expected unixlib directory missing at $UNIX_DIR" >&2
  exit 1
fi

echo "==> Slimming headers, static archives, and build-time dev tools..."
rm -rf "$STAGE/include"
find "$STAGE" \( -name '*.a' -o -name '*.la' \) -delete
for tool in widl wmc wrc winebuild winedump winegcc wineg++ winecpp winemaker function_grep.pl; do
  rm -f "$STAGE/bin/$tool"
done

echo "==> Bundling non-system Homebrew runtime dylibs..."
zsh "$REPO_ROOT/scripts/bundle-runtime-libs.sh" "$STAGE"

echo "==> Stripping debug symbols safely..."
for bin in "$STAGE/lib"/*.dylib(N) "$STAGE/lib/frame-gen"/*.dylib(N) "$UNIX_DIR"/*.so(N); do
  strip -S "$bin" >/dev/null 2>&1 || true
done

if [[ -x "${MINGW:-}/bin/llvm-strip" ]]; then
  for pe_dir in "$STAGE/lib/wine/aarch64-windows" "$STAGE/lib/wine/i386-windows"; do
    [[ -d "$pe_dir" ]] || continue
    for pe in "$pe_dir"/*.dll(N) "$pe_dir"/*.exe(N); do
      case "${pe:t}" in
        # Preserve FEX PE metadata, offline compiler resources, and ntdll.dll
        # (llvm-strip fills trailing .text padding after KiUserExceptionDispatcher with 0xCC).
        libarm64ecfex.dll|libwow64fex.dll|FEXOfflineCompiler*.exe|ntdll.dll) continue ;;
      esac
      "$MINGW/bin/llvm-strip" --strip-debug "$pe" >/dev/null 2>&1 || true
    done
  done
else
  echo "warn: $MINGW/bin/llvm-strip not found; skipping PE debug strip" >&2
fi

SIGN_IDENTITY="-"
if [[ "${BLACKWINE_ADHOC_SIGN:-0}" != "1" ]]; then
  if [[ -n "${BLACKWINE_SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$BLACKWINE_SIGN_IDENTITY"
  else
    detected_id="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
    if [[ -n "$detected_id" ]]; then
      SIGN_IDENTITY="$detected_id"
    fi
  fi
fi

PROFILE_PATH="${BLACKWINE_LOADER_PROFILE:-$BW_HOME/signing/blackwine-loader.provisionprofile}"
HAS_DEVID=0
[[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]] && HAS_DEVID=1

# Ensure raw loader binary exists before deciding whether to bundle as wine.app.
if [[ ! -f "$UNIX_DIR/wine" || -L "$UNIX_DIR/wine" ]] && [[ -f "$UNIX_DIR/wine.app/Contents/MacOS/wine" ]]; then
  cp -f "$UNIX_DIR/wine.app/Contents/MacOS/wine" "$UNIX_DIR/wine"
fi
if [[ ! -f "$UNIX_DIR/wine" && ! -f "$UNIX_DIR/wine.app/Contents/MacOS/wine" ]]; then
  echo "error: Wine unix loader missing in $UNIX_DIR" >&2
  exit 1
fi

USE_APP_BUNDLE=0
if [[ "$HAS_DEVID" == "1" && -f "$PROFILE_PATH" ]]; then
  USE_APP_BUNDLE=1
  echo "==> Wrapping Wine loader into wine.app (io.blackwine.loader, LSMinimumSystemVersion=27.0)..."
  mkdir -p "$UNIX_DIR/wine.app/Contents/MacOS"
  if [[ -f "$UNIX_DIR/wine" && ! -L "$UNIX_DIR/wine" ]]; then
    mv -f "$UNIX_DIR/wine" "$UNIX_DIR/wine.app/Contents/MacOS/wine"
  fi
  chmod 755 "$UNIX_DIR/wine.app/Contents/MacOS/wine"
  cat > "$UNIX_DIR/wine.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.blackwine.loader</string>
  <key>CFBundleName</key><string>BlackWine Loader</string>
  <key>CFBundleDisplayName</key><string>BlackWine Loader</string>
  <key>CFBundleExecutable</key><string>wine</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSPrincipalClass</key><string>WineApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>LSSupportsGameMode</key><true/>
  <key>GCSupportsGameMode</key><true/>
  <key>LSUIElement</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
</dict>
</plist>
PLIST
  cp -f "$PROFILE_PATH" "$UNIX_DIR/wine.app/Contents/embedded.provisionprofile"
  chmod 644 "$UNIX_DIR/wine.app/Contents/embedded.provisionprofile"
  rm -f "$STAGE/bin/wine"
  ln -s "../lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" "$STAGE/bin/wine"
else
  echo "==> Using raw Wine loader (ad-hoc / no provisioning profile active)..."
  rm -rf "$UNIX_DIR/wine.app"
  chmod 755 "$UNIX_DIR/wine"
  rm -f "$STAGE/bin/wine"
  ln -s "../lib/wine/aarch64-unix/wine" "$STAGE/bin/wine"
fi

echo "==> Copying licenses and generating SOURCES.md..."
LIC_DIR="$STAGE/licenses"
mkdir -p "$LIC_DIR"
cp -f "$REPO_ROOT/app/LICENSE" "$LIC_DIR/LICENSE"
cp -f "$REPO_ROOT/app/NOTICE.md" "$LIC_DIR/NOTICE.md"

for comp in wine fex mullion alloy; do
  src_dir="$BW_SRC/$comp"
  [[ -d "$src_dir" ]] || continue
  files=("$src_dir"/(LICENSE*|COPYING*|LICENCE*)(N-.))
  if [[ ${#files[@]} -gt 0 ]]; then
    mkdir -p "$LIC_DIR/$comp"
    cp -L "${files[@]}" "$LIC_DIR/$comp/"
  fi
  if [[ -d "$src_dir/LICENSES" ]]; then
    mkdir -p "$LIC_DIR/$comp/LICENSES"
    cp -RL "$src_dir/LICENSES/"* "$LIC_DIR/$comp/LICENSES/" 2>/dev/null || true
  fi
done

cat > "$STAGE/SOURCES.md" <<SOURCES
# BlackWine Runtime Source Offer & Pinned Commits

This BlackWine runtime package ($VERSION, macOS ARM64) contains free and open-source software components.
In accordance with the GNU GPL v3.0 and GNU LGPL v2.1+ licenses, full corresponding source code is published
at the pinned tags and commits below (matching \`sources.lock\`):

- **BlackWine Application & Packaging** (GPL-3.0-or-later)
  - Repository: https://github.com/JoseHuertasDev/blackwine
- **Wine 12+ ARM64 / ARM64EC / WoW64** (LGPL-2.1-or-later)
  - Fork: $WINE_FORK_HTTPS (tag \`$WINE_TAG\`, commit \`$WINE_COMMIT\`)
  - Upstream: $WINE_UPSTREAM
- **FEX ARM64EC / WoW64 x86/x64 Translator** (MIT)
  - Fork: $FEX_FORK_HTTPS (tag \`$FEX_TAG\`, commit \`$FEX_COMMIT\`)
  - Upstream: $FEX_UPSTREAM
- **Mullion / DXMT DirectX 10/11/12 -> Metal Engine** (LGPL-2.1-or-later)
  - Fork: $MULLION_FORK_HTTPS (tag \`$MULLION_TAG\`, commit \`$MULLION_COMMIT\`)
  - Upstream: $MULLION_UPSTREAM
- **Alloy Frame Generation Helper** (GPL-3.0)
  - Fork: $ALLOY_FORK_HTTPS (tag \`$ALLOY_TAG\`, commit \`$ALLOY_COMMIT\`)
  - Upstream: $ALLOY_UPSTREAM
- **Wine Mono** ($WINE_MONO_VERSION, LGPL/MIT/BSD)
  - Archive: $WINE_MONO_URL (SHA-256: \`$WINE_MONO_SHA256\`)

Full license texts are bundled under \`licenses/\`.
SOURCES

if [[ "$USE_APP_BUNDLE" == "1" ]]; then
  PROFILE_PLIST="/tmp/bw-loader-profile-$$.plist"
  security cms -D -i "$PROFILE_PATH" > "$PROFILE_PLIST" 2>/dev/null
  APP_ID="$(plutil -extract 'Entitlements.com\.apple\.application-identifier' raw "$PROFILE_PLIST" 2>/dev/null || true)"
  TEAM_ID="$(plutil -extract 'Entitlements.com\.apple\.developer\.team-identifier' raw "$PROFILE_PLIST" 2>/dev/null || true)"
  rm -f "$PROFILE_PLIST"
  if [[ -z "$APP_ID" || -z "$TEAM_ID" ]]; then
    echo "error: failed to read application-identifier/team-identifier from $PROFILE_PATH" >&2
    exit 1
  fi
  cat > "$ENT_PLIST" <<ENTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.application-identifier</key><string>${APP_ID}</string>
  <key>com.apple.developer.team-identifier</key><string>${TEAM_ID}</string>
  <key>com.apple.developer.cross-architecture-support</key><true/>
  <key>com.apple.security.cs.allow-jit</key><true/>
  <key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
  <key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
</dict>
</plist>
ENTPLIST
else
  cat > "$ENT_PLIST" <<'ENTPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.cross-architecture-support</key><true/>
  <key>com.apple.security.cs.allow-jit</key><true/>
  <key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
  <key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
</dict>
</plist>
ENTPLIST
fi

sign_binary() {
  local target="$1"
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$target"
  else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$target"
  fi
}

sign_loader() {
  local target="$1"
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --entitlements "$ENT_PLIST" "$target"
  else
    codesign --force --options runtime --timestamp --entitlements "$ENT_PLIST" --sign "$SIGN_IDENTITY" "$target"
  fi
}

echo "==> Signing runtime Mach-O binaries with identity: $SIGN_IDENTITY..."
while IFS= read -r dylib; do
  [[ -n "$dylib" ]] || continue
  sign_binary "$dylib"
done < <(find "$STAGE/lib" -type f -name '*.dylib' | sort)

for so in "$UNIX_DIR"/*.so(N); do
  sign_binary "$so"
done

if [[ -f "$STAGE/bin/wineserver" && ! -L "$STAGE/bin/wineserver" ]]; then
  sign_binary "$STAGE/bin/wineserver"
fi

if [[ "$USE_APP_BUNDLE" == "1" ]]; then
  sign_loader "$UNIX_DIR/wine.app"
  codesign --verify --strict --verbose=2 "$UNIX_DIR/wine.app"
else
  sign_loader "$UNIX_DIR/wine"
fi

echo "==> Verifying zero /opt/homebrew or /Users/ references in otool -L..."
HB="${HOMEBREW_PREFIX:-/opt/homebrew}"
BAD_REFS="$(
  {
    find "$STAGE/lib" -type f \( -name '*.dylib' -o -name '*.so' \) -print0
    if [[ -f "$STAGE/bin/wineserver" && ! -L "$STAGE/bin/wineserver" ]]; then
      printf '%s\0' "$STAGE/bin/wineserver"
    fi
    if [[ "$USE_APP_BUNDLE" == "1" ]]; then
      printf '%s\0' "$UNIX_DIR/wine.app/Contents/MacOS/wine"
    else
      printf '%s\0' "$UNIX_DIR/wine"
    fi
  } | xargs -0 otool -L 2>/dev/null | grep -E '^\t' | grep -E "(/opt/homebrew/|${HB}/|/Users/|/usr/local/)" || true
)"
if [[ -n "$BAD_REFS" ]]; then
  echo "error: non-portable Mach-O references found:" >&2
  echo "$BAD_REFS" >&2
  exit 1
fi

if [[ "${BLACKWINE_SKIP_WINE_SMOKE:-0}" != "1" ]]; then
  echo "==> Running smoke check: $STAGE/bin/wine --version..."
  WINE_VER="$("$STAGE/bin/wine" --version)"
  echo "    wine --version -> $WINE_VER"
fi

ARCHIVE_NAME="blackwine-runtime-$VERSION-arm64.tar.xz"
ARCHIVE="$OUT_DIR/$ARCHIVE_NAME"
INSTALLED_BYTES=$(( $(du -sk "$STAGE" | awk '{print $1}') * 1024 ))

echo "==> Compressing $ARCHIVE..."
rm -f "$ARCHIVE"
XZ_OPT="-T0 -6" tar --uid 0 --gid 0 --uname blackwine --gname blackwine -cJf "$ARCHIVE" -C "$STAGE" .

SHA256="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
DOWNLOAD_BYTES="$(stat -f %z "$ARCHIVE")"

if [[ -n "${BLACKWINE_RELEASE_BASE_URL:-}" ]]; then
  DOWNLOAD_URL="${BLACKWINE_RELEASE_BASE_URL%/}/$ARCHIVE_NAME"
else
  DOWNLOAD_URL="https://github.com/JoseHuertasDev/blackwine/releases/download/runtime-$VERSION/$ARCHIVE_NAME"
fi

python3 - "$OUT_DIR/components.json" "$VERSION" "$DOWNLOAD_URL" "$SHA256" "$DOWNLOAD_BYTES" "$INSTALLED_BYTES" "$WINE_COMMIT" "$FEX_COMMIT" "$MULLION_COMMIT" <<'PY'
import json
import sys

manifest_path, version, url, sha256, dl_bytes, inst_bytes, wine_sha, fex_sha, mullion_sha = sys.argv[1:10]
runtime_id = f"blackwine-runtime-{version}-arm64"

try:
    with open(manifest_path, "r", encoding="utf-8") as fh:
        manifest = json.load(fh)
    if not isinstance(manifest, dict):
        manifest = {}
except FileNotFoundError:
    manifest = {}

existing = manifest.get("runtimes")
if not isinstance(existing, list):
    existing = []

entry = {
    "id": runtime_id,
    "version": version,
    "name": f"BlackWine Runtime {version} (ARM64)",
    "url": url,
    "sha256": sha256,
    "downloadBytes": int(dl_bytes),
    "installedBytes": int(inst_bytes),
    "minimumMacOS": "27.0",
    "wineCommit": wine_sha,
    "fexCommit": fex_sha,
    "mullionCommit": mullion_sha,
}

out = {
    "schemaVersion": 1,
    "runtimes": [entry] + [r for r in existing if isinstance(r, dict) and r.get("id") != runtime_id],
}

with open(manifest_path, "w", encoding="utf-8") as fh:
    json.dump(out, fh, indent=2)
    fh.write("\n")
PY

echo "==> Packaged $ARCHIVE ($((DOWNLOAD_BYTES / 1048576)) MiB compressed, $((INSTALLED_BYTES / 1048576)) MiB installed)"
echo "    sha256: $SHA256"
echo "    manifest: $OUT_DIR/components.json"
