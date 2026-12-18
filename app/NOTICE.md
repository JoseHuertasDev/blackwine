# Open-Source Notices & Attribution

`BlackWine` is free software licensed under **GNU General Public License v3.0 or later** (`LICENSE`).

BlackWine builds on upstream open-source projects (Wine, FEX, DXMT, Mullion, and Alloy) under GPL, LGPL, MIT, and zlib licenses. We integrate them, send patches upstream, and publish all fork source code.

## BlackWine

Native Swift 6 app for Apple Silicon, launcher, prefix manager, and packaging.

- [BlackWine (JoseHuertasDev/blackwine)](https://github.com/JoseHuertasDev/blackwine) (GNU GPL-3.0-or-later): Main application, CLI, and native macOS integration engine.

## WineHQ & MetalSharp-Wine

Native ARM64 Win32/Win64 compatibility layer with WoW64 and ARM64EC support.

- [WineHQ](https://www.winehq.org) (GNU LGPL-2.1-or-later): Base Windows API implementation and executable loader.
- [metalsharp/MetalSharp-Wine](https://github.com/metalsharp/MetalSharp-Wine) (GNU LGPL-2.1-or-later): Wine ARM64 integration with FEX and Metal on Apple Silicon.
- [Fork JoseHuertasDev/MetalSharp-Wine](https://github.com/JoseHuertasDev/MetalSharp-Wine) (GNU LGPL-2.1-or-later): blackwine/wine branch with bundled loader support for Apple Developer ID.

## FEX-Emu

JIT translation and AOT caching from x86/x86-64 instructions to native ARM64 without Rosetta 2.

- [FEX-Emu/FEX](https://github.com/FEX-Emu/FEX) (MIT): Fast x86/x86-64 emulator for ARM64EC and WoW64.
- [Branch blackwine/fex (JoseHuertasDev/MetalSharp-Wine)](https://github.com/JoseHuertasDev/MetalSharp-Wine/tree/blackwine/fex) (MIT): macOS 27 build configuration with Hardware TSO and AOT cache.

## Mullion & DXMT

Direct translation from Direct3D 10, 11, and 12 to Apple Metal 4 and Metal 3.2, plus MetalFX.

- [dttdrv/mullion](https://github.com/dttdrv/mullion) (GNU LGPL-2.1-or-later / MIT / zlib): DX12-to-Metal engine with Metal 4, MetalFX, and DXIL support.
- [3Shain/dxmt](https://github.com/3Shain/dxmt) (GNU LGPL-2.1-or-later / MIT / zlib): Direct3D 10/11-to-Metal translation layer.
- [Fork JoseHuertasDev/mullion](https://github.com/JoseHuertasDev/mullion) (GNU LGPL-2.1-or-later / MIT / zlib): Per-generation Apple Silicon tuning patches and HUD-free metrics.

## Alloy

Apple Silicon UX reference, dxmt-alloy patches, and libAlloyFrameGen frame generation.

- [FlakeIdea/alloy](https://github.com/FlakeIdea/alloy) (GNU GPL-3.0 / LGPL-2.1-or-later): UX patterns, dxmt-alloy ports, and optional libAlloyFrameGen library.

## WineMetalGL

OpenGL-over-Metal support for classic engines and games.

- [metalsharp/WineMetalGL](https://github.com/metalsharp/WineMetalGL) (GNU LGPL-3.0): Native translation of OpenGL calls onto Metal.

## Runtime dependencies & toolchains

.NET support, TLS encryption, typography, input handling, shaders, and cross-compilation libraries.

- [Wine Mono](https://gitlab.winehq.org/mono/wine-mono) (GNU LGPL / MIT / BSD): .NET Framework and CLR runtime for Windows applications.
- [AMD FidelityFX SDK headers](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK) (MIT): ffx_api headers used for FSR-to-MetalFX compatibility.
- [GnuTLS](https://www.gnutls.org) (GNU LGPL-2.1-or-later): HTTPS/TLS support for Windows clients, stores, and launchers.
- [FreeType](https://freetype.org) (FTL / GNU GPL-2.0): Font rendering and ClearType in the graphics subsystem.
- [SDL2](https://www.libsdl.org) (zlib): Controller, gamepad, and input event layer.
- [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) (ISC / Apache-2.0 with LLVM Exception): PE/ARM64EC/x86_64 cross-compiler toolchain for engine DLLs.
- [LLVM](https://llvm.org) (Apache-2.0 with LLVM Exception): Compiler and shader/code optimization infrastructure.

## Clean-Room & Technical Telemetry Notice

- This software is provided **AS IS**, without warranty of any kind.
- **Zero proprietary Apple translation components:** BlackWine contains zero proprietary Apple translation frameworks or binaries; the entire graphics stack runs on open-source code (Wine, FEX, Mullion/DXMT, WineMetalGL, and native macOS Metal).
- **Anonymized technical telemetry:** per the Terms of Use, official builds send anonymous technical diagnostics (hardware, aggregated FPS/frame time metrics, and redacted crash signatures) when a session ends or fails, with zero personal files, tokens, usernames, or IP addresses. In source builds without `BLACKWINE_TELEMETRY_URL`, telemetry stays completely disabled.
- **GPL/LGPL source code:** all forks and modifications are available at [https://github.com/JoseHuertasDev/blackwine](https://github.com/JoseHuertasDev/blackwine).
