#!/bin/zsh
# Build build/blackwine.app (native ARM64 macOS Swift 6 app, zero Rosetta 2, GPL-3.0).
# Usage:
#   zsh scripts/build-app.sh [debug|release] [--embed-runtime]
set -euo pipefail

REPO_ROOT="${${(%):-%x}:A:h:h}"
APP_PKG="$REPO_ROOT/app"
CONFIG="release"
EMBED_RUNTIME=0

for arg in "$@"; do
  case "$arg" in
    debug|release) CONFIG="$arg" ;;
    --embed-runtime) EMBED_RUNTIME=1 ;;
    *) echo "Uso: $0 [debug|release] [--embed-runtime]" >&2; exit 2 ;;
  esac
done

echo "==> Building blackwine ($CONFIG, arm64-apple-macosx15.0)..."
(
  cd "$APP_PKG"
  swift build -c "$CONFIG" --product blackwine --triple arm64-apple-macosx15.0
  swift build -c "$CONFIG" --product blackwinectl --triple arm64-apple-macosx15.0
)

BIN_DIR="$(cd "$APP_PKG" && swift build -c "$CONFIG" --triple arm64-apple-macosx15.0 --show-bin-path)"
OUT_APP="$REPO_ROOT/build/blackwine.app"
rm -rf "$OUT_APP"
mkdir -p "$OUT_APP/Contents/MacOS" "$OUT_APP/Contents/Resources"

cp "$BIN_DIR/blackwine" "$OUT_APP/Contents/MacOS/blackwine"
cp "$BIN_DIR/blackwinectl" "$OUT_APP/Contents/MacOS/blackwinectl"
chmod 755 "$OUT_APP/Contents/MacOS/blackwine" "$OUT_APP/Contents/MacOS/blackwinectl"

# Copy GPL-3.0 license and attribution notices into bundle Resources.
cp "$APP_PKG/LICENSE" "$OUT_APP/Contents/Resources/LICENSE"
cp "$APP_PKG/NOTICE.md" "$OUT_APP/Contents/Resources/NOTICE.md"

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
  <key>CFBundleName</key><string>blackwine</string>
  <key>CFBundleDisplayName</key><string>blackwine</string>
  <key>CFBundleIdentifier</key><string>io.blackwine.app</string>
  <key>CFBundleExecutable</key><string>blackwine</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>blackwine contributors (GNU GPL-3.0)</string>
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

if [[ "$EMBED_RUNTIME" == "1" ]]; then
  RUNTIME_SRC="${BLACKWINE_RUNTIME:-$HOME/.blackwine/runtime}"
  if [[ ! -x "$RUNTIME_SRC/bin/wine" ]]; then
    echo "error: --embed-runtime solicitado pero no se encontró $RUNTIME_SRC/bin/wine" >&2
    exit 1
  fi
  echo "==> Embedding ARM64 runtime from $RUNTIME_SRC..."
  ditto "$RUNTIME_SRC" "$OUT_APP/Contents/Resources/runtime"
  zsh "$REPO_ROOT/scripts/bundle-runtime-libs.sh" "$OUT_APP/Contents/Resources/runtime"
  ENT="$(mktemp -t bw-ent).plist"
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
  for loader in "$OUT_APP/Contents/Resources/runtime/bin/wine" "$OUT_APP/Contents/Resources/runtime/lib/wine/aarch64-unix/wine"; do
    if [[ -f "$loader" && ! -L "$loader" ]]; then
      codesign --force --sign - --entitlements "$ENT" "$loader"
    fi
  done
  rm -f "$ENT"
fi

codesign --force --sign - "$OUT_APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$OUT_APP" >/dev/null 2>&1 || true
echo "==> Built $OUT_APP (arm64-only, zero Rosetta)"
