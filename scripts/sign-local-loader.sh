#!/bin/zsh
# Ad-hoc sign the Wine ARM64 loader with cross-architecture entitlements for local dev on macOS 27
# (requires amfi_get_out_of_my_way=1 or csrutil enable --without debug).
set -euo pipefail
source "${0:A:h}/env.sh"

ENT="$BW_BUILD/blackwine-loader.entitlements"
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

CANDIDATES=(
  "$BW_RUNTIME/bin/wine"
  "$BW_RUNTIME/lib/wine/aarch64-unix/wine"
  "$BW_RUNTIME/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
)

for bin in "${CANDIDATES[@]}"; do
  if [[ -f "$bin" && ! -L "$bin" ]]; then
    codesign --force --sign - --entitlements "$ENT" "$bin"
    echo "signed: $bin"
  fi
done
