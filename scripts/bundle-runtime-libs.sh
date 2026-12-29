#!/bin/zsh
# Bundle Homebrew runtime shared libraries required by Wine (freetype, gnutls, SDL2, gettext)
# into a self-contained runtime tree and rewrite install_names / RPATHs so the embedded runtime
# has zero /opt/homebrew or /Users references.
#
# Usage: zsh scripts/bundle-runtime-libs.sh <runtime-dir>
set -euo pipefail

RUNTIME_DIR="${1:?usage: $0 <runtime-dir>}"
LIB_DIR="$RUNTIME_DIR/lib"
UNIX_DIR="$RUNTIME_DIR/lib/wine/aarch64-unix"
HB="${HOMEBREW_PREFIX:-/opt/homebrew}"

mkdir -p "$LIB_DIR"

# Top-level dylibs Wine dlopen()s at runtime on macOS
ROOT_DYLIBS=(
  "$HB/opt/freetype/lib/libfreetype.6.dylib"
  "$HB/opt/gnutls/lib/libgnutls.30.dylib"
  "$HB/opt/sdl2/lib/libSDL2-2.0.0.dylib"
  "$HB/opt/sdl3/lib/libSDL3.0.dylib"
  "$HB/opt/gettext/lib/libintl.8.dylib"
)

typeset -A COPIED

bundle_dylib() {
  local src="$1"
  [[ -e "$src" ]] || return 0
  local real_src="${src:A}"
  local base="${src:t}"
  local dst="$LIB_DIR/$base"

  if [[ -n "${COPIED[$base]:-}" ]]; then
    return 0
  fi
  COPIED[$base]=1

  cp -f "$real_src" "$dst"
  chmod 755 "$dst"
  install_name_tool -id "@loader_path/$base" "$dst" 2>/dev/null || true

  local dep
  while IFS= read -r dep; do
    [[ -z "$dep" ]] && continue
    local dep_base="${dep:t}"
    local dep_path="$dep"
    if [[ "$dep" == @rpath/* ]]; then
      local cand
      for cand in "$HB/lib/$dep_base" "${real_src:h}/$dep_base"; do
        if [[ -e "$cand" ]]; then
          dep_path="$cand"
          break
        fi
      done
    fi
    if [[ -e "$dep_path" ]]; then
      bundle_dylib "$dep_path"
      install_name_tool -change "$dep" "@loader_path/$dep_base" "$dst" 2>/dev/null || true
    fi
  done < <(otool -L "$dst" | tail -n +2 | awk '{print $1}' | grep -E "^($HB/|@rpath/|/usr/local/)" || true)

  codesign --force --sign - "$dst" >/dev/null 2>&1 || true
}

echo "==> Bundling non-system dylibs into $LIB_DIR..."
for d in "${ROOT_DYLIBS[@]}"; do
  if [[ -e "$d" ]]; then
    bundle_dylib "$d"
  else
    echo "warn: optional dylib not found: $d" >&2
  fi
done

# sdl2-compat dlopen()s @loader_path/libSDL3.dylib rather than linking via LC_LOAD_DYLIB.
if [[ -f "$LIB_DIR/libSDL3.0.dylib" ]]; then
  ln -sfn "libSDL3.0.dylib" "$LIB_DIR/libSDL3.dylib"
fi

echo "==> Rewriting Wine unixlib RPATHs and absolute install names..."
for so in "$UNIX_DIR"/*.so; do
  [[ -f "$so" ]] || continue
  so_base="${so:t}"
  cur_id="$(otool -D "$so" | tail -n +2 | head -n 1 || true)"
  if [[ "$cur_id" == /Users/* || "$cur_id" == "$HB"/* ]]; then
    install_name_tool -id "@rpath/$so_base" "$so" 2>/dev/null || true
  fi
  if otool -l "$so" | grep -q "path $HB/lib "; then
    install_name_tool -rpath "$HB/lib" "@loader_path/../.." "$so" 2>/dev/null || true
  fi
  codesign --force --sign - "$so" >/dev/null 2>&1 || true
done

echo "==> Verifying zero /opt/homebrew or /Users references in bundled runtime..."
BAD="$(otool -L "$LIB_DIR"/*.dylib(N) "$UNIX_DIR"/*.so(N) "$RUNTIME_DIR/lib/frame-gen"/*.dylib(N) 2>/dev/null \
  | grep -E '^\t' | grep -E "($HB/|/Users/)" || true)"
if [[ -n "$BAD" ]]; then
  echo "error: non-portable dylib references remain:" >&2
  echo "$BAD" >&2
  exit 1
fi
echo "==> Bundled runtime libraries verified portable."
