#!/bin/zsh
# Build, sign, package (.dmg + .zip), optionally notarize, and emit latest.json + SHA256SUMS.txt
# for a BlackWine macOS ARM64 release.
#
# Usage:
#   zsh scripts/release.sh [version] [--no-embed-runtime]
#
# By default, builds an all-in-one DMG/ZIP with the slimmed signed ARM64
# Wine + FEX + Mullion runtime embedded inside BlackWine.app (compressed with
# ULMO / LZMA). Pass --no-embed-runtime to omit the embedded runtime.
#
# Environment overrides:
#   BLACKWINE_VERSION           Release version (default: 1.0.0)
#   BLACKWINE_SIGN_IDENTITY     Developer ID Application identity (auto-detected if omitted)
#   BLACKWINE_ADHOC_SIGN=1      Force ad-hoc signing (local testing only)
#   BLACKWINE_LOADER_PROFILE    Provisioning profile when runtime is embedded
#   BLACKWINE_NOTARY_PROFILE    xcrun notarytool keychain profile name for notarization + stapling
#   BLACKWINE_RELEASE_BASE_URL  Base URL for download links in dist/latest.json
#   BLACKWINE_UPDATE_FEED_URL   Update feed URL embedded into BlackWine.app Info.plist
#   BLACKWINE_RELEASE_NOTES     Custom release notes text for dist/latest.json
set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n '2,15p' "$0"
  exit 0
fi

REPO_ROOT="${${(%):-%x}:A:h:h}"
source "$REPO_ROOT/sources.lock"

EMBED_RUNTIME=1
VERSION_ARG=""
for arg in "$@"; do
  case "$arg" in
    --embed-runtime) EMBED_RUNTIME=1 ;;
    --no-embed-runtime) EMBED_RUNTIME=0 ;;
    -*)
      echo "error: unknown flag '$arg'" >&2
      exit 2
      ;;
    *)
      if [[ -z "$VERSION_ARG" ]]; then
        VERSION_ARG="$arg"
      else
        echo "error: unexpected extra argument '$arg'" >&2
        exit 2
      fi
      ;;
  esac
done

VERSION="${VERSION_ARG:-${BLACKWINE_VERSION:-1.0.0}}"
case "$VERSION" in
  ""|*[!A-Za-z0-9._+-]*)
    echo "error: invalid release version '$VERSION' (allowed: A-Za-z0-9._+-)" >&2
    exit 2
    ;;
esac

export BLACKWINE_VERSION="$VERSION"
export BLACKWINE_UPDATE_FEED_URL="${BLACKWINE_UPDATE_FEED_URL:-https://github.com/JoseHuertasDev/blackwine/releases/latest/download/latest.json}"

BUILD_ARGS=(release)
if [[ "$EMBED_RUNTIME" == "1" ]]; then
  BUILD_ARGS+=(--embed-runtime)
fi

echo "==> Building BlackWine.app $VERSION..."
zsh "$REPO_ROOT/scripts/build-app.sh" "${BUILD_ARGS[@]}"

APP_BUNDLE=""
for candidate in "$REPO_ROOT/build/BlackWine.app" "$REPO_ROOT/build/blackwine.app"; do
  if [[ -d "$candidate" ]]; then
    APP_BUNDLE="$candidate"
    break
  fi
done
if [[ -z "$APP_BUNDLE" ]]; then
  echo "error: built app bundle not found under $REPO_ROOT/build/" >&2
  exit 1
fi

SIGN_IDENTITY=""
if [[ "${BLACKWINE_ADHOC_SIGN:-0}" != "1" ]]; then
  if [[ -n "${BLACKWINE_SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$BLACKWINE_SIGN_IDENTITY"
  else
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
  fi
fi

ENT_PLIST=""
cleanup() {
  rm -rf "${STAGE:-}" "${ENT_PLIST:-}"
}
trap cleanup EXIT

if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "==> Signing app bundle with $SIGN_IDENTITY (Hardened Runtime + timestamp)..."
  if [[ -d "$APP_BUNDLE/Contents/Frameworks" ]]; then
    while IFS= read -r item; do
      [[ -n "$item" ]] || continue
      codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$item"
    done < <(find "$APP_BUNDLE/Contents/Frameworks" -maxdepth 2 \( -name '*.dylib' -o -name '*.framework' \) | sort)
  fi

  EMBEDDED_RT="$APP_BUNDLE/Contents/Resources/runtime"
  if [[ -d "$EMBEDDED_RT" ]]; then
    PROFILE_PATH="${BLACKWINE_LOADER_PROFILE:-${HOME}/.blackwine/signing/blackwine-loader.provisionprofile}"
    ENT_PLIST="/tmp/bw-release-loader-ent-$$.plist"
    if [[ -f "$PROFILE_PATH" ]]; then
      PROFILE_PLIST="/tmp/bw-release-profile-$$.plist"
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
    while IFS= read -r lib; do
      [[ -n "$lib" ]] || continue
      codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$lib"
    done < <(find "$EMBEDDED_RT/lib" -type f \( -name '*.dylib' -o -name '*.so' \) | sort)
    if [[ -f "$EMBEDDED_RT/bin/wineserver" && ! -L "$EMBEDDED_RT/bin/wineserver" ]]; then
      codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$EMBEDDED_RT/bin/wineserver"
    fi
    if [[ -d "$EMBEDDED_RT/lib/wine/aarch64-unix/wine.app" ]]; then
      if [[ -f "$PROFILE_PATH" ]]; then
        cp -f "$PROFILE_PATH" "$EMBEDDED_RT/lib/wine/aarch64-unix/wine.app/Contents/embedded.provisionprofile"
        chmod 644 "$EMBEDDED_RT/lib/wine/aarch64-unix/wine.app/Contents/embedded.provisionprofile"
      fi
      codesign --force --options runtime --timestamp --entitlements "$ENT_PLIST" --sign "$SIGN_IDENTITY" "$EMBEDDED_RT/lib/wine/aarch64-unix/wine.app"
    elif [[ -f "$EMBEDDED_RT/lib/wine/aarch64-unix/wine" && ! -L "$EMBEDDED_RT/lib/wine/aarch64-unix/wine" ]]; then
      codesign --force --options runtime --timestamp --entitlements "$ENT_PLIST" --sign "$SIGN_IDENTITY" "$EMBEDDED_RT/lib/wine/aarch64-unix/wine"
    fi
  fi

  if [[ -f "$APP_BUNDLE/Contents/MacOS/blackwinectl" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/blackwinectl"
  fi
  if [[ -f "$APP_BUNDLE/Contents/MacOS/blackwine-host" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/blackwine-host"
  fi
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "warn: no Developer ID Application identity active; leaving ad-hoc signature (local testing only)" >&2
fi

echo "==> Verifying app signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

DIST_DIR="$REPO_ROOT/dist"
mkdir -p "$DIST_DIR"

DMG_NAME="BlackWine-$VERSION-arm64.dmg"
ZIP_NAME="BlackWine-$VERSION-arm64.zip"
DMG="$DIST_DIR/$DMG_NAME"
ZIP="$DIST_DIR/$ZIP_NAME"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/bw-release-stage.XXXXXX")"
ditto --norsrc --noextattr --noqtn --noacl "$APP_BUNDLE" "$STAGE/BlackWine.app"
ln -s /Applications "$STAGE/Applications"
python3 "$REPO_ROOT/scripts/dmg-layout.py" "$STAGE"

echo "==> Creating $DMG (ULMO LZMA)..."
rm -f "$DMG"
hdiutil create -volname "Drag BlackWine → Applications" -srcfolder "$STAGE" -ov -format ULMO "$DMG" >/dev/null
if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi

if [[ -n "${BLACKWINE_NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting $DMG for notarization (profile: $BLACKWINE_NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG" --keychain-profile "$BLACKWINE_NOTARY_PROFILE" --wait
  echo "==> Stapling notarization ticket to $DMG..."
  xcrun stapler staple "$DMG"
  echo "==> Assessing Gatekeeper acceptance..."
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  xcrun stapler staple "$STAGE/BlackWine.app" >/dev/null 2>&1 || true
else
  echo "warn: BLACKWINE_NOTARY_PROFILE is unset; skipping notarization and stapling" >&2
fi

echo "==> Creating $ZIP..."
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$STAGE/BlackWine.app" "$ZIP"

BUILD_NUMBER="$(plutil -extract CFBundleVersion raw "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo 1)"
ZIP_SHA256="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
ZIP_SIZE="$(stat -f %z "$ZIP")"

if [[ -n "${BLACKWINE_RELEASE_BASE_URL:-}" ]]; then
  UPDATE_URL="${BLACKWINE_RELEASE_BASE_URL%/}/$ZIP_NAME"
else
  UPDATE_URL="https://github.com/JoseHuertasDev/blackwine/releases/download/v$VERSION/$ZIP_NAME"
fi

RELEASE_NOTES="${BLACKWINE_RELEASE_NOTES:-BlackWine $VERSION (Native Apple Silicon ARM64 for macOS 27.0+, Wine ${WINE_COMMIT[1,7]}, FEX ${FEX_COMMIT[1,7]}, Mullion ${MULLION_COMMIT[1,7]})}"

python3 - "$DIST_DIR/latest.json" "$VERSION" "$BUILD_NUMBER" "$UPDATE_URL" "$ZIP_SHA256" "$ZIP_SIZE" "$RELEASE_NOTES" <<'PY'
import json
import sys

out_path, version, build, url, sha256, size, notes = sys.argv[1:8]
payload = {
    "version": version,
    "build": build,
    "url": url,
    "sha256": sha256,
    "size": int(size),
    "minimumSystemVersion": "27.0",
    "notes": notes,
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, indent=2)
    fh.write("\n")
PY

echo "==> Writing $DIST_DIR/SHA256SUMS.txt..."
(
  cd "$DIST_DIR"
  SUM_FILES=("$DMG_NAME" "$ZIP_NAME")
  if [[ "$EMBED_RUNTIME" == "0" ]]; then
    for rt_tar in runtime/*.tar.xz(N); do
      SUM_FILES+=("$rt_tar")
    done
  fi
  shasum -a 256 "${SUM_FILES[@]}" > SHA256SUMS.txt
)

echo "==> Release artifacts ready in $DIST_DIR:"
ls -lh "$DMG" "$ZIP" "$DIST_DIR/latest.json" "$DIST_DIR/SHA256SUMS.txt"
