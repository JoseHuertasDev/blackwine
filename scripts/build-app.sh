#!/bin/zsh
# Build build/BlackWine.app (native ARM64 macOS Swift 6 app, zero Rosetta 2, GPL-3.0).
# Usage:
#   zsh scripts/build-app.sh [debug|release] [--embed-runtime]
set -euo pipefail

REPO_ROOT="${${(%):-%x}:A:h:h}"
APP_PKG="$REPO_ROOT/app"
CONFIG="release"
EMBED_RUNTIME=0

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

source "$REPO_ROOT/sources.lock"

for arg in "$@"; do
  case "$arg" in
    debug|release) CONFIG="$arg" ;;
    --embed-runtime) EMBED_RUNTIME=1 ;;
    *) echo "Uso: $0 [debug|release] [--embed-runtime]" >&2; exit 2 ;;
  esac
done

BW_HOME="${BW_HOME:-$HOME/.blackwine}"
BW_SRC="${BW_SRC:-$BW_HOME/src}"

resolve_component_commit() {
  local name="$1" tag="$2"
  local sha=""
  if [[ -d "$BW_SRC/$name/.git" ]]; then
    sha="$(git -C "$BW_SRC/$name" rev-parse --verify "refs/tags/${tag}^{commit}" 2>/dev/null || true)"
  fi
  if [[ -n "$sha" ]]; then
    print -r -- "$sha"
  elif [[ "$EMBED_RUNTIME" == "1" ]]; then
    echo "error: could not resolve tag '$tag' for '$name' in $BW_SRC/$name" >&2
    exit 1
  else
    print -r -- "$tag"
  fi
}

WINE_COMMIT="$(resolve_component_commit wine "$WINE_TAG")"
FEX_COMMIT="$(resolve_component_commit fex "$FEX_TAG")"
MULLION_COMMIT="$(resolve_component_commit mullion "$MULLION_TAG")"
ALLOY_COMMIT="$(resolve_component_commit alloy "$ALLOY_TAG")"

echo "==> Building BlackWine ($CONFIG, arm64-apple-macosx15.0)..."
(
  cd "$APP_PKG"
  swift build -c "$CONFIG" --product blackwine --triple arm64-apple-macosx15.0
  swift build -c "$CONFIG" --product blackwinectl --triple arm64-apple-macosx15.0
  swift build -c "$CONFIG" --product blackwine-host --triple arm64-apple-macosx15.0
  swift build -c "$CONFIG" --product blackwine-mcp --triple arm64-apple-macosx15.0
)

BIN_DIR="$(cd "$APP_PKG" && swift build -c "$CONFIG" --triple arm64-apple-macosx15.0 --show-bin-path)"
OUT_APP="$REPO_ROOT/build/BlackWine.app"
rm -rf "$REPO_ROOT/build/blackwine.app" "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources"

cp "$BIN_DIR/blackwine" "$OUT_APP/Contents/MacOS/blackwine"
cp "$BIN_DIR/blackwinectl" "$OUT_APP/Contents/MacOS/blackwinectl"
cp "$BIN_DIR/blackwine-host" "$OUT_APP/Contents/MacOS/blackwine-host"
cp "$BIN_DIR/blackwine-mcp" "$OUT_APP/Contents/MacOS/blackwine-mcp"
chmod 755 "$OUT_APP/Contents/MacOS/blackwine" "$OUT_APP/Contents/MacOS/blackwinectl" "$OUT_APP/Contents/MacOS/blackwine-host" "$OUT_APP/Contents/MacOS/blackwine-mcp"

# Copy GPL-3.0 license and attribution notices into bundle Resources.
cp "$APP_PKG/LICENSE" "$OUT_APP/Contents/Resources/LICENSE"
cp "$APP_PKG/NOTICE.md" "$OUT_APP/Contents/Resources/NOTICE.md"

# Bundle agent skill and Claude Desktop .mcpb extension into Resources.
mkdir -p "$OUT_APP/Contents/Resources/skills/blackwine"
cp "$REPO_ROOT/skills/blackwine/SKILL.md" "$OUT_APP/Contents/Resources/skills/blackwine/SKILL.md"
chmod 644 "$OUT_APP/Contents/Resources/skills/blackwine/SKILL.md"
python3 "$REPO_ROOT/scripts/build-mcpb.py" \
  --output "$OUT_APP/Contents/Resources/BlackWine.mcpb" \
  --version "${BLACKWINE_VERSION:-0.1.0}"

# Bundle FEX AOT .pdata pre-seeding script into Resources/scripts/.
mkdir -p "$OUT_APP/Contents/Resources/scripts"
cp "$REPO_ROOT/scripts/fex-preseed-pdata.py" "$OUT_APP/Contents/Resources/scripts/fex-preseed-pdata.py"
chmod 644 "$OUT_APP/Contents/Resources/scripts/fex-preseed-pdata.py"

# Generate sleek monochrome/graphite Apple-style AppIcon.icns using Swift CoreGraphics.
ICON_GEN="$(mktemp -t bw-icon).swift"
cat > "$ICON_GEN" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments[1]

func drawIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let rounded = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Graphite obsidian squircle with subtle top sheen
    ctx.saveGState()
    ctx.addPath(rounded)
    ctx.clip()
    let grad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1.0),
            CGColor(red: 0.06, green: 0.06, blue: 0.075, alpha: 1.0),
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(grad, start: CGPoint(x: s / 2, y: s - inset), end: CGPoint(x: s / 2, y: inset), options: [])

    // Subtle metallic ruby/wine glow at center-bottom
    let glow = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 0.55, green: 0.09, blue: 0.20, alpha: 0.42),
            CGColor(red: 0.55, green: 0.09, blue: 0.20, alpha: 0.0),
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: s * 0.5, y: s * 0.34), startRadius: 0,
        endCenter: CGPoint(x: s * 0.5, y: s * 0.34), endRadius: s * 0.44,
        options: []
    )
    ctx.restoreGState()

    // Crisp four-pane window glyph (translucent pearl white)
    let gridSize = s * 0.38
    let gap = s * 0.036
    let pane = (gridSize - gap) / 2
    let gx = (s - gridSize) / 2
    let gy = (s - gridSize) / 2
    let paneRadius = pane * 0.22

    ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.98, alpha: 0.94))
    for row in 0..<2 {
        for col in 0..<2 {
            let pr = CGRect(
                x: gx + CGFloat(col) * (pane + gap),
                y: gy + CGFloat(row) * (pane + gap),
                width: pane,
                height: pane
            )
            let p = CGPath(roundedRect: pr, cornerWidth: paneRadius, cornerHeight: paneRadius, transform: nil)
            ctx.addPath(p)
            ctx.fillPath()
        }
    }

    // Specular hairline rim
    ctx.addPath(rounded)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    return ctx.makeImage()!
}

func pngData(_ img: CGImage) -> Data {
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

func be32(_ v: UInt32) -> [UInt8] {
    [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
}

var body = Data()
for (fourCC, size) in [("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)] {
    let png = pngData(drawIcon(size: size))
    body.append(contentsOf: fourCC.utf8)
    body.append(contentsOf: be32(UInt32(8 + png.count)))
    body.append(png)
}
var icns = Data()
icns.append(contentsOf: "icns".utf8)
icns.append(contentsOf: be32(UInt32(8 + body.count)))
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outPath), options: .atomic)
SWIFT
swift "$ICON_GEN" "$OUT_APP/Contents/Resources/AppIcon.icns"
rm -f "$ICON_GEN"

BUILD_NUMBER="$(git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
SHORT_VERSION="${BLACKWINE_VERSION:-0.1.0}"

cat > "$OUT_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>BlackWine</string>
  <key>CFBundleDisplayName</key><string>BlackWine</string>
  <key>CFBundleIdentifier</key><string>io.blackwine.app</string>
  <key>CFBundleExecutable</key><string>blackwine</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>es</string>
  </array>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>BlackWine contributors (GNU GPL-3.0)</string>
  <key>BlackWineWineCommit</key><string>${WINE_COMMIT:-}</string>
  <key>BlackWineFEXCommit</key><string>${FEX_COMMIT:-}</string>
  <key>BlackWineMullionCommit</key><string>${MULLION_COMMIT:-}</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>io.blackwine.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>blackwine</string>
        <string>ea</string>
        <string>link2ea</string>
        <string>origin</string>
        <string>origin2</string>
        <string>luna2ea</string>
      </array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Windows Executable</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>exe</string>
      </array>
      <key>LSItemContentTypes</key>
      <array>
        <string>com.microsoft.windows-executable</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Windows Installer Package</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>msi</string>
      </array>
      <key>LSItemContentTypes</key>
      <array>
        <string>com.microsoft.msi-installer</string>
      </array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.windows-executable</string>
      <key>UTTypeDescription</key><string>Windows Executable (.exe)</string>
      <key>UTTypeConformsTo</key>
      <array>
        <string>public.data</string>
        <string>public.executable</string>
      </array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
          <string>exe</string>
        </array>
      </dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.msi-installer</string>
      <key>UTTypeDescription</key><string>Windows Installer Package (.msi)</string>
      <key>UTTypeConformsTo</key>
      <array>
        <string>public.data</string>
      </array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
          <string>msi</string>
        </array>
      </dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

if [[ -n "${BLACKWINE_COMPONENTS_URL:-}" ]]; then
  plutil -replace BlackWineComponentsURL -string "$BLACKWINE_COMPONENTS_URL" "$OUT_APP/Contents/Info.plist"
fi
if [[ -n "${BLACKWINE_UPDATE_FEED_URL:-}" ]]; then
  plutil -replace BlackWineUpdateFeedURL -string "$BLACKWINE_UPDATE_FEED_URL" "$OUT_APP/Contents/Info.plist"
fi
if [[ -n "${BLACKWINE_TELEMETRY_URL:-}" ]]; then
  plutil -replace BlackWineTelemetryURL -string "$BLACKWINE_TELEMETRY_URL" "$OUT_APP/Contents/Info.plist"
fi
if [[ -n "${BLACKWINE_SPONSORS_URL:-}" ]]; then
  plutil -replace BlackWineSponsorsURL -string "$BLACKWINE_SPONSORS_URL" "$OUT_APP/Contents/Info.plist"
fi

IDENTITY="$(detect_sign_identity)"
BLACKWINE_LOADER_PROFILE="${BLACKWINE_LOADER_PROFILE:-$HOME/.blackwine/signing/blackwine-loader.provisionprofile}"
TEMP_FILES=()
cleanup_temps() {
  for f in "${TEMP_FILES[@]}"; do
    [[ -n "$f" ]] && rm -f "$f"
  done
}
trap cleanup_temps EXIT

if [[ "$EMBED_RUNTIME" == "1" ]]; then
  RUNTIME_SRC="${BLACKWINE_RUNTIME:-$HOME/.blackwine/runtime}"
  if [[ ! -x "$RUNTIME_SRC/bin/wine" && ! -x "$RUNTIME_SRC/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" ]]; then
    echo "error: --embed-runtime requested but neither $RUNTIME_SRC/bin/wine nor $RUNTIME_SRC/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine was found" >&2
    exit 1
  fi
  echo "==> Embedding ARM64 runtime from $RUNTIME_SRC..."
  EMB_RT="$OUT_APP/Contents/Resources/runtime"
  EMB_UNIX="$EMB_RT/lib/wine/aarch64-unix"
  ditto "$RUNTIME_SRC" "$EMB_RT"

  echo "==> Slimming headers, static archives, and build-time dev tools..."
  rm -rf "$EMB_RT/include"
  find "$EMB_RT" \( -name '*.a' -o -name '*.la' \) -delete
  for devtool in widl wmc wrc winebuild winedump winegcc wineg++ winecpp winemaker function_grep.pl; do
    rm -f "$EMB_RT/bin/$devtool"
  done

  zsh "$REPO_ROOT/scripts/bundle-runtime-libs.sh" "$EMB_RT"

  echo "==> Stripping debug symbols safely..."
  for bin in "$EMB_RT/lib"/*.dylib(N) "$EMB_RT/lib/frame-gen"/*.dylib(N) "$EMB_UNIX"/*.so(N); do
    strip -S "$bin" >/dev/null 2>&1 || true
  done

  MINGW_DIR="${MINGW:-$HOME/.blackwine/toolchain/llvm-mingw-$LLVM_MINGW_VERSION-ucrt-macos-universal}"
  if [[ -x "$MINGW_DIR/bin/llvm-strip" ]]; then
    for pe_dir in "$EMB_RT/lib/wine/aarch64-windows" "$EMB_RT/lib/wine/i386-windows"; do
      [[ -d "$pe_dir" ]] || continue
      for pe in "$pe_dir"/*.dll(N) "$pe_dir"/*.exe(N); do
        case "${pe:t}" in
          # Preserve FEX PE metadata, offline compiler resources, and ntdll.dll
          # (llvm-strip fills trailing .text padding after KiUserExceptionDispatcher with 0xCC).
          libarm64ecfex.dll|libwow64fex.dll|FEXOfflineCompiler*.exe|ntdll.dll) continue ;;
        esac
        "$MINGW_DIR/bin/llvm-strip" --strip-debug "$pe" >/dev/null 2>&1 || true
      done
    done
  else
    echo "warn: $MINGW_DIR/bin/llvm-strip not found; skipping PE debug strip" >&2
  fi

  echo "==> Copying licenses and generating SOURCES.md..."
  LIC_DIR="$EMB_RT/licenses"
  SRC_ROOT="${BW_SRC:-$HOME/.blackwine/src}"
  mkdir -p "$LIC_DIR"
  cp -f "$APP_PKG/LICENSE" "$LIC_DIR/LICENSE"
  cp -f "$APP_PKG/NOTICE.md" "$LIC_DIR/NOTICE.md"

  for comp in wine fex mullion alloy; do
    comp_dir="$SRC_ROOT/$comp"
    [[ -d "$comp_dir" ]] || continue
    lic_files=("$comp_dir"/(LICENSE*|COPYING*|LICENCE*)(N-.))
    if [[ ${#lic_files[@]} -gt 0 ]]; then
      mkdir -p "$LIC_DIR/$comp"
      cp -L "${lic_files[@]}" "$LIC_DIR/$comp/"
    fi
    if [[ -d "$comp_dir/LICENSES" ]]; then
      mkdir -p "$LIC_DIR/$comp/LICENSES"
      cp -RL "$comp_dir/LICENSES/"* "$LIC_DIR/$comp/LICENSES/" 2>/dev/null || true
    fi
  done

  if [[ "$SHORT_VERSION" == *-local.* ]]; then
    SOURCE_NOTICE='This local test build can include tags that have not yet been published.'
  else
    SOURCE_NOTICE='In accordance with the GNU GPL v3.0 and GNU LGPL v2.1+ licenses, full corresponding source code is published
at the pinned tags and commits below (matching `sources.lock`):'
  fi
  cat > "$EMB_RT/SOURCES.md" <<SOURCES
# BlackWine Runtime Source Offer & Pinned Commits

This embedded BlackWine runtime ($SHORT_VERSION, macOS ARM64) contains free and open-source software components.
$SOURCE_NOTICE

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

  ENT="$(mktemp -t bw-ent).plist"
  TEMP_FILES+=("$ENT")

  if [[ "$IDENTITY" != "-" && -f "$BLACKWINE_LOADER_PROFILE" ]]; then
    echo "==> Wrapping & signing embedded Wine Loader with identity: $IDENTITY"
    PROFILE_PLIST="$(mktemp -t bw-profile).plist"
    TEMP_FILES+=("$PROFILE_PLIST")
    security cms -D -i "$BLACKWINE_LOADER_PROFILE" > "$PROFILE_PLIST" 2>/dev/null
    APP_ID="$(plutil -extract 'Entitlements.com\.apple\.application-identifier' raw "$PROFILE_PLIST")"
    TEAM_ID="$(plutil -extract 'Entitlements.com\.apple\.developer\.team-identifier' raw "$PROFILE_PLIST")"
    if [[ -z "$APP_ID" || -z "$TEAM_ID" ]]; then
      echo "error: failed to extract application-identifier/team-identifier from $BLACKWINE_LOADER_PROFILE" >&2
      exit 1
    fi

    EMB_WINE_APP="$EMB_UNIX/wine.app"
    mkdir -p "$EMB_WINE_APP/Contents/MacOS"
    if [[ -f "$EMB_UNIX/wine" && ! -L "$EMB_UNIX/wine" ]]; then
      cp -f "$EMB_UNIX/wine" "$EMB_WINE_APP/Contents/MacOS/wine"
      rm -f "$EMB_UNIX/wine"
      ln -s "wine.app/Contents/MacOS/wine" "$EMB_UNIX/wine"
    elif [[ ! -f "$EMB_WINE_APP/Contents/MacOS/wine" ]]; then
      FALLBACK_ORIG="${BW_HOME:-$HOME/.blackwine}/build/wine-loader-orig"
      if [[ -f "$FALLBACK_ORIG" ]]; then
        cp -f "$FALLBACK_ORIG" "$EMB_WINE_APP/Contents/MacOS/wine"
      else
        echo "error: embedded Wine ARM64 loader missing at $EMB_UNIX/wine and $EMB_WINE_APP/Contents/MacOS/wine" >&2
        exit 1
      fi
    fi
    chmod 755 "$EMB_WINE_APP/Contents/MacOS/wine"
    cp -f "$BLACKWINE_LOADER_PROFILE" "$EMB_WINE_APP/Contents/embedded.provisionprofile"
    chmod 644 "$EMB_WINE_APP/Contents/embedded.provisionprofile"

    cat > "$EMB_WINE_APP/Contents/Info.plist" <<'LOADERPLIST'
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
LOADERPLIST

    cat > "$ENT" <<ENTPLIST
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

    for lib in "$EMB_RT/lib/"*.dylib(N) "$EMB_RT/lib/frame-gen/"*.dylib(N) "$EMB_UNIX/"*.so(N) "$EMB_UNIX/"*.dylib(N); do
      if [[ -f "$lib" && ! -L "$lib" ]]; then
        codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
      fi
    done
    if [[ -f "$EMB_RT/bin/wineserver" && ! -L "$EMB_RT/bin/wineserver" ]]; then
      codesign --force --options runtime --timestamp --sign "$IDENTITY" "$EMB_RT/bin/wineserver"
    fi
    for tool in "$EMB_RT/bin/"*(N); do
      [[ "$tool" == "$EMB_RT/bin/wine" || "$tool" == "$EMB_RT/bin/wineserver" ]] && continue
      if [[ -f "$tool" && ! -L "$tool" ]] && file -b "$tool" 2>/dev/null | grep -q "Mach-O"; then
        codesign --force --options runtime --timestamp --sign "$IDENTITY" "$tool"
      fi
    done

    codesign --force --options runtime --timestamp --sign "$IDENTITY" --entitlements "$ENT" "$EMB_WINE_APP"
    codesign --verify --deep --strict "$EMB_WINE_APP"

    if [[ ! -L "$EMB_RT/bin/wine" || "$(readlink "$EMB_RT/bin/wine" 2>/dev/null || true)" != "../lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" ]]; then
      TMP_LINK="$EMB_RT/bin/.wine.symlink.$$"
      rm -f "$TMP_LINK"
      ln -s "../lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" "$TMP_LINK"
      mv -f "$TMP_LINK" "$EMB_RT/bin/wine"
    fi
  else
    cat > "$ENT" <<'ENTPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.cross-architecture-support</key><true/>
  <key>com.apple.security.cs.allow-jit</key><true/>
  <key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
</dict>
</plist>
ENTPLIST
    for lib in "$EMB_RT/lib/"*.dylib(N) "$EMB_RT/lib/frame-gen/"*.dylib(N) "$EMB_UNIX/"*.so(N) "$EMB_UNIX/"*.dylib(N); do
      if [[ -f "$lib" && ! -L "$lib" ]]; then
        codesign --force --sign - "$lib"
      fi
    done
    if [[ -f "$EMB_RT/bin/wineserver" && ! -L "$EMB_RT/bin/wineserver" ]]; then
      codesign --force --sign - "$EMB_RT/bin/wineserver"
    fi
    if [[ -d "$EMB_UNIX/wine.app" ]]; then
      codesign --force --sign - --entitlements "$ENT" "$EMB_UNIX/wine.app"
    fi
    for loader in "$EMB_RT/bin/wine" "$EMB_UNIX/wine"; do
      if [[ -f "$loader" && ! -L "$loader" ]]; then
        codesign --force --sign - --entitlements "$ENT" "$loader"
      fi
    done
  fi

  echo "==> Verifying zero /opt/homebrew, /usr/local, or /Users references in embedded runtime..."
  HB="${HOMEBREW_PREFIX:-/opt/homebrew}"
  BAD_REFS="$(
    {
      find "$EMB_RT/lib" -type f \( -name '*.dylib' -o -name '*.so' \) -print0
      if [[ -f "$EMB_RT/bin/wineserver" && ! -L "$EMB_RT/bin/wineserver" ]]; then
        printf '%s\0' "$EMB_RT/bin/wineserver"
      fi
      if [[ -f "$EMB_UNIX/wine.app/Contents/MacOS/wine" ]]; then
        printf '%s\0' "$EMB_UNIX/wine.app/Contents/MacOS/wine"
      elif [[ -f "$EMB_UNIX/wine" && ! -L "$EMB_UNIX/wine" ]]; then
        printf '%s\0' "$EMB_UNIX/wine"
      fi
    } | xargs -0 otool -L 2>/dev/null | grep -E '^\t' | grep -E "(/opt/homebrew/|${HB}/|/Users/|/usr/local/)" || true
  )"
  if [[ -n "$BAD_REFS" ]]; then
    echo "error: non-portable Mach-O references remain in embedded runtime:" >&2
    echo "$BAD_REFS" >&2
    exit 1
  fi
fi

if [[ "$IDENTITY" != "-" ]]; then
  echo "==> Signing $OUT_APP with identity: $IDENTITY"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT_APP/Contents/MacOS/blackwinectl"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT_APP/Contents/MacOS/blackwine-host"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT_APP/Contents/MacOS/blackwine-mcp"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT_APP/Contents/MacOS/blackwine"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT_APP"
else
  echo "==> Ad-hoc signing $OUT_APP"
  codesign --force --sign - "$OUT_APP/Contents/MacOS/blackwinectl"
  codesign --force --sign - "$OUT_APP/Contents/MacOS/blackwine-host"
  codesign --force --sign - "$OUT_APP/Contents/MacOS/blackwine-mcp"
  codesign --force --sign - "$OUT_APP/Contents/MacOS/blackwine"
  codesign --force --sign - "$OUT_APP"
fi

codesign --verify --deep --strict --verbose=2 "$OUT_APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$OUT_APP" >/dev/null 2>&1 || true
echo "==> Built $OUT_APP (arm64-only, zero Rosetta)"
