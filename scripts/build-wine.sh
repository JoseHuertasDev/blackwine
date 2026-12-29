#!/bin/zsh
# Configure, build, install, and ad-hoc sign Wine 12.0-rc1 native ARM64 + ARM64EC + WoW64.
# Usage: zsh scripts/build-wine.sh [configure|build|install|sign|all]
set -euo pipefail
source "${0:A:h}/env.sh"

SRC="$BW_SRC/wine"
INST="$BW_RUNTIME"
STEP="${1:-all}"

if [[ ! -f "$SRC/configure" ]]; then
  echo "error: Wine source not found at $SRC" >&2
  exit 1
fi

if [[ "$STEP" == "configure" || "$STEP" == "all" ]]; then
  # Apple M1+ baseline ISA for Wine PE ARM64/ARM64EC DLLs (enables LSE atomics instead of
  # ARMv8.0 LL/SC loops without -mcpu=apple-m1 loop alignment, avoiding LLVM #47432 in COFF/SEH).
  # Omitting -g from per-arch PE CFLAGS (including x86_64 for FLAG_ARM64EC_X64 objects) prevents
  # configure from enabling DWARF debug info bloat across PE DLLs (including ntdll.dll, which
  # package-runtime.sh cannot llvm-strip safely).
  PE_ARM64_CFLAGS="${BW_PE_ARM64_CFLAGS:--O2 -march=armv8.5-a+crc+lse+dotprod+fp16+crypto}"
  PE_I386_CFLAGS="${BW_PE_I386_CFLAGS:--O2}"
  PE_X86_64_CFLAGS="${BW_PE_X86_64_CFLAGS:--O2}"
  echo "==> Configuring Wine 12 ARM64/ARM64EC/i386 (host=$BW_HOST_CPU, pe_arm64='$PE_ARM64_CFLAGS')..."
  (
    cd "$SRC"
    aarch64_CFLAGS="$PE_ARM64_CFLAGS" \
    arm64ec_CFLAGS="$PE_ARM64_CFLAGS" \
    i386_CFLAGS="$PE_I386_CFLAGS" \
    x86_64_CFLAGS="$PE_X86_64_CFLAGS" \
    ./configure \
      --prefix="$INST" \
      --enable-archs=arm64ec,aarch64,i386 \
      --with-mingw=llvm-mingw \
      --with-opengl \
      --with-gnutls \
      --with-coreaudio \
      --with-freetype \
      --with-gettext \
      --with-pthread \
      --with-sdl \
      --without-x \
      --without-wayland \
      --without-gstreamer \
      --without-ffmpeg \
      --without-oss \
      --without-alsa \
      --without-pulse \
      --without-udev \
      --without-v4l2 \
      --without-sane \
      --without-pcsclite \
      --without-krb5 \
      --without-pcap \
      --without-usb \
      --without-netapi \
      --without-dbus \
      --without-cups \
      --without-capi \
      --without-gphoto \
      2>&1 | tee "$BW_LOGS/wine-configure.log"
  ) || {
    echo "configure failed; check $BW_LOGS/wine-configure.log" >&2
    exit 1
  }
fi

if [[ "$STEP" == "build" || "$STEP" == "all" ]]; then
  echo "==> Building Wine (-j$JOBS)..."
  make -C "$SRC" -j"$JOBS" > "$BW_LOGS/wine-make.log" 2>&1
  echo "==> Wine build finished."
fi

if [[ "$STEP" == "install" || "$STEP" == "all" ]]; then
  echo "==> Installing Wine into $INST..."
  make -C "$SRC" -j"$JOBS" install > "$BW_LOGS/wine-install.log" 2>&1
  echo "==> Wine install finished."
  # Stage open-source SIL OFL Liberation fonts under the metric-compatible names listed in
  # wine.inf [FontFiles] so prefixes initialize cleanly and Unity/dynamic-font apps find them.
  FONT_DEST="$INST/share/wine/fonts"
  FONT_SRC=""
  for candidate in "$HOME/Library/Fonts" "/Library/Fonts" "/opt/homebrew/share/fonts"; do
    if [[ -f "$candidate/LiberationSans-Regular.ttf" ]]; then
      FONT_SRC="$candidate"
      break
    fi
  done
  if [[ -n "$FONT_SRC" && -d "$FONT_DEST" ]]; then
    echo "==> Staging Liberation fonts from $FONT_SRC into $FONT_DEST..."
    cp -f "$FONT_SRC/LiberationSans-Regular.ttf"    "$FONT_DEST/arial.ttf"
    cp -f "$FONT_SRC/LiberationSans-Bold.ttf"       "$FONT_DEST/arialbd.ttf"
    cp -f "$FONT_SRC/LiberationSans-Italic.ttf"     "$FONT_DEST/ariali.ttf"
    cp -f "$FONT_SRC/LiberationSans-BoldItalic.ttf" "$FONT_DEST/arialbi.ttf"
    cp -f "$FONT_SRC/LiberationSerif-Regular.ttf"    "$FONT_DEST/times.ttf"
    cp -f "$FONT_SRC/LiberationSerif-Bold.ttf"       "$FONT_DEST/timesbd.ttf"
    cp -f "$FONT_SRC/LiberationSerif-Italic.ttf"     "$FONT_DEST/timesi.ttf"
    cp -f "$FONT_SRC/LiberationSerif-BoldItalic.ttf" "$FONT_DEST/timesbi.ttf"
    cp -f "$FONT_SRC/LiberationMono-Regular.ttf"    "$FONT_DEST/cour.ttf"
    cp -f "$FONT_SRC/LiberationMono-Bold.ttf"       "$FONT_DEST/courbd.ttf"
    cp -f "$FONT_SRC/LiberationMono-Italic.ttf"     "$FONT_DEST/couri.ttf"
    cp -f "$FONT_SRC/LiberationMono-BoldItalic.ttf" "$FONT_DEST/courbi.ttf"
  else
    echo "warn: Liberation fonts not found (brew install --cask font-liberation); skipping font staging" >&2
  fi
  # Wine's `make install` overwrites d3d12/d3d12core/dxgi/d3d11/d3d10core with stock Wine stubs.
  # Re-apply staged Mullion/DXMT binaries automatically when present so DX10-12 stays intact.
  if [[ -f "$BW_BUILD/dxmt-stage/aarch64-windows/d3d12core.dll" ]]; then
    zsh "${0:A:h}/build-dx12.sh" install
  fi
fi

if [[ "$STEP" == "sign" || "$STEP" == "all" ]]; then
  zsh "${0:A:h}/sign-local-loader.sh"
fi
