#!/bin/zsh
# Sign the Wine ARM64 loader with cross-architecture entitlements for local dev on macOS 27+.
# Uses Developer ID Application + provisioning profile when available (wrapping wine.app),
# falling back to ad-hoc signing (`-`) when BLACKWINE_ADHOC_SIGN=1 or no identity/profile exists.
set -euo pipefail
source "${0:A:h}/env.sh"

detect_sign_identity() {
  if [[ "${BLACKWINE_ADHOC_SIGN:-0}" == "1" ]]; then
    print -r -- "-"
    return 0
  fi
  if [[ -n "${BLACKWINE_SIGN_IDENTITY:-}" ]]; then
    print -r -- "$BLACKWINE_SIGN_IDENTITY"
    return 0
  fi
  local detected
  detected="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
    | head -n 1 || true)"
  if [[ -n "$detected" ]]; then
    print -r -- "$detected"
  else
    print -r -- "-"
  fi
}

IDENTITY="$(detect_sign_identity)"
BLACKWINE_LOADER_PROFILE="${BLACKWINE_LOADER_PROFILE:-$HOME/.blackwine/signing/blackwine-loader.provisionprofile}"
ENT="$BW_BUILD/blackwine-loader.entitlements"
PROFILE_PLIST=""
trap '[[ -n "$PROFILE_PLIST" ]] && rm -f "$PROFILE_PLIST"' EXIT

if [[ "$IDENTITY" != "-" && -f "$BLACKWINE_LOADER_PROFILE" ]]; then
  echo "==> Wrapping & signing BlackWine Loader with identity: $IDENTITY"
  PROFILE_PLIST="$(mktemp -t bw-profile).plist"
  security cms -D -i "$BLACKWINE_LOADER_PROFILE" > "$PROFILE_PLIST" 2>/dev/null
  APP_ID="$(plutil -extract 'Entitlements.com\.apple\.application-identifier' raw "$PROFILE_PLIST")"
  TEAM_ID="$(plutil -extract 'Entitlements.com\.apple\.developer\.team-identifier' raw "$PROFILE_PLIST")"
  if [[ -z "$APP_ID" || -z "$TEAM_ID" ]]; then
    echo "error: failed to extract application-identifier/team-identifier from $BLACKWINE_LOADER_PROFILE" >&2
    exit 1
  fi

  RAW_LOADER="$BW_RUNTIME/lib/wine/aarch64-unix/wine"
  RAW_LOADER_ORIG="$BW_BUILD/wine-loader-orig"
  if [[ -f "$RAW_LOADER" && ! -L "$RAW_LOADER" ]]; then
    if [[ ! -f "$RAW_LOADER_ORIG" || "$RAW_LOADER" -nt "$RAW_LOADER_ORIG" ]]; then
      cp -f "$RAW_LOADER" "$RAW_LOADER_ORIG"
      chmod 755 "$RAW_LOADER_ORIG"
    fi
  fi
  if [[ ! -f "$RAW_LOADER_ORIG" ]]; then
    echo "error: raw ARM64 wine loader not found at $RAW_LOADER or $RAW_LOADER_ORIG" >&2
    exit 1
  fi

  WINE_APP="$BW_RUNTIME/lib/wine/aarch64-unix/wine.app"
  mkdir -p "$WINE_APP/Contents/MacOS"
  cp -f "$RAW_LOADER_ORIG" "$WINE_APP/Contents/MacOS/wine"
  chmod 755 "$WINE_APP/Contents/MacOS/wine"
  cp -f "$BLACKWINE_LOADER_PROFILE" "$WINE_APP/Contents/embedded.provisionprofile"
  chmod 644 "$WINE_APP/Contents/embedded.provisionprofile"

  cat > "$WINE_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>io.blackwine.loader</string>
  <key>CFBundleName</key>
  <string>BlackWine Loader</string>
  <key>CFBundleExecutable</key>
  <string>wine</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>12.0</string>
  <key>CFBundleVersion</key>
  <string>12.0</string>
  <key>NSPrincipalClass</key>
  <string>WineApplication</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.games</string>
  <key>LSSupportsGameMode</key>
  <true/>
  <key>GCSupportsGameMode</key>
  <true/>
  <key>LSUIElement</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>27.0</string>
</dict>
</plist>
PLIST

  cat > "$ENT" <<ENTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.application-identifier</key>
  <string>${APP_ID}</string>
  <key>com.apple.developer.team-identifier</key>
  <string>${TEAM_ID}</string>
  <key>com.apple.developer.cross-architecture-support</key>
  <true/>
  <key>com.apple.security.cs.allow-jit</key>
  <true/>
  <key>com.apple.security.cs.allow-unsigned-executable-memory</key>
  <true/>
  <key>com.apple.security.cs.disable-library-validation</key>
  <true/>
  <key>com.apple.security.cs.allow-dyld-environment-variables</key>
  <true/>
</dict>
</plist>
ENTPLIST

  if [[ -f "$BW_RUNTIME/bin/wineserver" && ! -L "$BW_RUNTIME/bin/wineserver" ]]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$BW_RUNTIME/bin/wineserver"
  fi
  for lib in "$BW_RUNTIME/lib/"*.dylib(N) "$BW_RUNTIME/lib/frame-gen/"*.dylib(N) "$BW_RUNTIME/lib/wine/aarch64-unix/"*.so(N); do
    if [[ -f "$lib" && ! -L "$lib" ]]; then
      codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
    fi
  done

  codesign --force --options runtime --timestamp --sign "$IDENTITY" --entitlements "$ENT" "$WINE_APP"
  codesign --verify --deep --strict "$WINE_APP"
  echo "signed & verified: $WINE_APP"

  BIN_WINE="$BW_RUNTIME/bin/wine"
  BIN_WINE_ORIG="$BW_BUILD/bin-wine-orig"
  if [[ -f "$BIN_WINE" && ! -L "$BIN_WINE" ]]; then
    if [[ ! -f "$BIN_WINE_ORIG" || "$BIN_WINE" -nt "$BIN_WINE_ORIG" ]]; then
      cp -f "$BIN_WINE" "$BIN_WINE_ORIG"
      chmod 755 "$BIN_WINE_ORIG"
    fi
  fi
  TMP_LINK="$BW_RUNTIME/bin/.wine.symlink.$$"
  rm -f "$TMP_LINK"
  ln -s "../lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" "$TMP_LINK"
  mv -f "$TMP_LINK" "$BIN_WINE"
  echo "symlinked: $BIN_WINE -> ../lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
else
  echo "==> Ad-hoc signing Wine ARM64 loader (dev fallback; requires csrutil enable --without debug on macOS 27)"
  cat > "$ENT" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.cross-architecture-support</key>
  <true/>
  <key>com.apple.security.cs.allow-jit</key>
  <true/>
  <key>com.apple.security.cs.allow-unsigned-executable-memory</key>
  <true/>
  <key>com.apple.security.cs.disable-library-validation</key>
  <true/>
</dict>
</plist>
EOF

  if [[ -d "$BW_RUNTIME/lib/wine/aarch64-unix/wine.app" ]]; then
    codesign --force --sign - --entitlements "$ENT" "$BW_RUNTIME/lib/wine/aarch64-unix/wine.app"
    echo "signed: $BW_RUNTIME/lib/wine/aarch64-unix/wine.app"
  fi

  for bin in "$BW_RUNTIME/bin/wine" "$BW_RUNTIME/lib/wine/aarch64-unix/wine"; do
    if [[ -f "$bin" && ! -L "$bin" ]]; then
      codesign --force --sign - --entitlements "$ENT" "$bin"
      echo "signed: $bin"
    fi
  done
fi
