<img src="assets/icon.svg" width="64" height="64" alt="">

# blackwine

Run Windows software and games on Apple Silicon (ARM64) Macs at native speed: **no Rosetta 2, no virtual machine, and 100% open source**.

## Architecture (Native ARM64 Stack)

blackwine combines native open-source components for macOS ARM64, maintains clean public forks pinned in [`sources.lock`](sources.lock), and contributes improvements upstream:

```
Windows App (x86 / x64 / ARM64)
  ├── x86/x64 CPU  ──▶ FEX (JoseHuertasDev/MetalSharp-Wine @ blackwine/fex, MIT) + HW TSO + AOT cache
  ├── Win32 / NT   ──▶ Native ARM64 / ARM64EC Wine 12.0+ (JoseHuertasDev/MetalSharp-Wine @ blackwine/wine, LGPL-2.1+)
  ├── D3D 10/11/12 ──▶ Mullion / DXMT (JoseHuertasDev/mullion @ blackwine, LGPL-2.1+) Metal 4 + FSR 3.1/MetalFX + HDR
  ├── OpenGL / D3D9──▶ WineMetalGL (LGPL-3.0, Milestone 2)
  └── macOS App    ──▶ Native Swift 6 app (app/, GPL-3.0-or-later)
```

## Clean-Room Build (from scratch on Apple Silicon)

```zsh
# 1. Install Homebrew dependencies, toolchains (llvm-mingw + LLVM 15.0.7), Wine Mono ARM64, and clone pinned forks
zsh scripts/bootstrap.sh

# 2. Build the native ARM64 runtime (Wine + FEX + Mullion/DXMT + optional Frame Gen)
zsh scripts/build-wine.sh all
zsh scripts/build-fex.sh all
zsh scripts/build-dx12.sh all
zsh scripts/build-dx12.sh framegen

# 3. Run clean-room checks and package blackwine.app with a portable embedded runtime
zsh tools/cleanroom/check.sh --strict-sources
zsh scripts/build-app.sh release --embed-runtime
```

## Current Status

- **Native ARM64 Runtime + FEX + Mullion Metal 4:** Built and running with 0% Rosetta 2, including Wine Mono ARM64 (`11.3.0`), Retina 200% DPI, ClearType, Apple Game Mode, `winemac.drv` fixes, clean Wine process shutdown, and launcher URL scheme support (including EA App).
- **macOS App (`app/`):** Written in Swift 6 (`blackwine.app` + `blackwinectl`) with double-click `.exe`/`.msi` installation, PE icon extraction, `~/Applications/blackwine/` app launchers, and background FEX AOT compilation.
- **Pinned Public Forks ([`sources.lock`](sources.lock)):** All modifications to `mullion`, `wine`, and `fex` live on clean branches in `JoseHuertasDev/mullion` and `JoseHuertasDev/MetalSharp-Wine`.

## Documentation

| Looking for… | Read |
|---|---|
| Product rules & repo map | [CLAUDE.md](CLAUDE.md) |
| Consolidated current status | [docs/estado/2026-12-17-estado-actual.md](docs/estado/2026-12-17-estado-actual.md) |
| Architecture decision record | [docs/adr/0001-arquitectura-wine-arm64-fex.md](docs/adr/0001-arquitectura-wine-arm64-fex.md) |
| Current milestone roadmap | [docs/plan/0004-plan-wine-arm64.md](docs/plan/0004-plan-wine-arm64.md) |
| FEX HW TSO & AOT technical spec | [docs/specs/0030-fex-tso-aot.md](docs/specs/0030-fex-tso-aot.md) |
| Pinned commits & forks | [sources.lock](sources.lock) |

## Licenses

blackwine is free software and respects the license of every component:
- **macOS App (`app/`) and optional `libAlloyFrameGen*.dylib`:** GPL-3.0-or-later (see [app/LICENSE](app/LICENSE) and [app/NOTICE.md](app/NOTICE.md))
- **Wine and Mullion / DXMT (including `dxmt-alloy` ports):** LGPL-2.1-or-later
- **WineMetalGL:** LGPL-3.0
- **FEX and AMD FidelityFX headers (`ffx_api/`):** MIT
