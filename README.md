<img src="assets/icon.svg" width="64" height="64" alt="">

# BlackWine

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](app/LICENSE)
[![Platform: Apple Silicon macOS 27+](https://img.shields.io/badge/Platform-Apple%20Silicon%20macOS%2027%2B-black.svg)](#system-requirements)
[![Buy me a Cafecito](https://img.shields.io/badge/Cafecito-Invitame%20un%20cafecito-00AEEF?style=flat)](https://cafecito.app/jhuertasdev)
[![Sponsor on GitHub](https://img.shields.io/badge/GitHub%20Sponsors-Support%20BlackWine-EA4AAA?style=flat&logo=githubsponsors)](https://github.com/sponsors/JoseHuertasDev)

BlackWine is a native ARM64 Windows compatibility layer for Apple Silicon on macOS 27+. It runs Windows apps and games directly on macOS instead of inside a virtual machine or Rosetta 2, ships in English and Español, and is open source under GPL-3.0.

## Install

Download the ARM64 DMG from [GitHub Releases](https://github.com/JoseHuertasDev/blackwine/releases/latest), drag `BlackWine.app` to `Applications`, and open it. The signed ARM64 Wine + FEX + Mullion engine is bundled inside the app (~200–250 MB compressed DMG), with no Homebrew or Rosetta needed.

---

## Highlights

- **Native ARM64 stack:** Runs Windows apps through ARM64/ARM64EC Wine 12+, FEX with Hardware TSO and a persistent AOT cache, and Mullion/DXMT directly on Apple Metal 4 and Metal 3.2.
- **Folder import and Finder installers:** Drop an already-installed game folder (without moving or modifying its files) or double-click any `.exe` or `.msi` installer to install into the shared Windows system and create a launcher in `~/Applications/BlackWine/`.
- **Shared dependencies:** Choose **Install a dependency** for a Windows redistributable. Programs in the shared Windows system use the same installed dependencies and Steam client.
- **Bilingual UI (English and Español):** Matches your macOS language automatically and switches live in onboarding or Settings.
- **Hardware and live condition checks:** Verifies chip, macOS version, RAM, and disk space at startup, flags Low Power Mode, battery power, or thermal throttling during sessions, and bundles an in-app Graphics & Performance Guide.
- **Crash diagnostics:** Surfaces troubleshooting hints when a Windows process exits unexpectedly, runs out of memory, or misses a DLL.

## System Requirements

| Component | Requirement |
| --- | --- |
| Processor | Apple Silicon (M1 or newer; Intel Macs are not supported) |
| macOS | macOS 27.0 or later |
| Unified Memory | 16 GB recommended for modern games (8 GB works with a warning for Windows apps and light games) |
| Storage | 5 GB minimum free space for the engine and app environments |

> [!NOTE]
> Games that require Windows kernel-level anti-cheat drivers (such as EasyAntiCheat, BattlEye, or Vanguard) are incompatible with macOS and cannot run in BlackWine.

## Architecture (Native ARM64 Stack)

BlackWine combines open-source components for macOS ARM64, keeps public forks pinned in [`sources.lock`](sources.lock), and sends improvements upstream:

```
Windows App (x86 / x64 / ARM64)
  ├── x86/x64 CPU  ──▶ FEX (JoseHuertasDev/MetalSharp-Wine @ blackwine/fex, MIT) + HW TSO + AOT cache
  ├── Win32 / NT   ──▶ Native ARM64 / ARM64EC Wine 12.0+ (JoseHuertasDev/MetalSharp-Wine @ blackwine/wine, LGPL-2.1+)
  ├── D3D 10/11/12 ──▶ Mullion / DXMT (JoseHuertasDev/mullion @ main, LGPL-2.1+) Metal 4 + FSR 3.1/MetalFX + HDR
  ├── OpenGL / D3D9──▶ WineMetalGL (LGPL-3.0, planned post-v1.0)
  └── macOS App    ──▶ Native Swift 6 bilingual app (app/, GPL-3.0-or-later)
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

# 3. Run clean-room checks and package BlackWine.app with a slimmed, portable embedded runtime
zsh tools/cleanroom/check.sh --strict-sources
zsh scripts/build-app.sh release --embed-runtime

# Package an all-in-one release DMG + ZIP (ULMO compressed, embedded runtime by default)
zsh scripts/release.sh 1.0.0

# Optional: split runtime (.tar.xz + components.json) and app-only DMG
# zsh scripts/package-runtime.sh
# zsh scripts/release.sh 1.0.0 --no-embed-runtime
```

## Local CI & Signoff

BlackWine runs verification locally on Apple Silicon instead of relying on hosted GitHub Actions runners. The signoff CLI runs the full check suite (clean-room boundaries, docs map/links/tests, release & signoff script tests, telemetry worker tests, and `swift test`) and posts a GitHub commit status with context `signoff` via `gh api` (wire-compatible with `basecamp/gh-signoff`):

```zsh
# Run all checks locally while developing (works on a dirty working tree; does not contact GitHub)
zsh scripts/signoff.sh run

# Push a feature branch after all checks pass on a clean tree and post the `signoff` commit status
zsh scripts/signoff.sh --push

# Inspect signoff status for HEAD, or inspect/migrate branch protection on `main`
zsh scripts/signoff.sh status
zsh scripts/signoff.sh protection show
zsh scripts/signoff.sh protection apply --yes
```

Pass `--strict-sources` before a release to also verify pinned external forks in `BW_HOME/src`. See [tools/README.md](tools/README.md) for all subcommands.

## Publish a beta

Use a clean, full checkout with tags, a prepared Wine and FEX runtime in `BW_HOME` (defaults to `~/.blackwine`), and the clean sources and toolchains pinned in [sources.lock](sources.lock). Use a dedicated build directory if another session is using the runtime. Sign in with GitHub CLI and configure a Developer ID Application identity, the loader provisioning profile and the `blackwine-notary` keychain profile. Override the profile names with `BLACKWINE_LOADER_PROFILE` and `BLACKWINE_NOTARY_PROFILE`.

Commit the release notes under `docs/estado/` using the tag as the filename with a Markdown extension. The first paragraph is the single-line update summary. Push the release commit and run [publish-beta.py](scripts/publish-beta.py) with the exact next version. For example, the commands for [beta 13](docs/estado/v0.1.0-beta.13.md) are shown below.

```zsh
python3 scripts/publish-beta.py 0.1.0-beta.13
python3 scripts/publish-beta.py 0.1.0-beta.13 --publish
```

The first command runs preflight checks. Use `--build` to build and notarize locally. The `--publish` command runs the tests, rebuilds Mullion and Alloy, signs and notarizes the release, checks the update ZIP and uploads four assets to a draft. It compares their GitHub digests with the local files before publishing as Latest for the in-app updater. A failed upload can leave a draft for inspection. The script never overwrites a published tag. Signing timestamps and notarization tickets vary between builds.

## Transparent Anonymous Technical Telemetry

To catch GPU or FEX regressions by Mac model and app, official BlackWine releases send an anonymous technical report when a session closes or fails (after accepting the Terms of Use on first launch):

- **What is sent:** Apple Silicon chip model, RAM size, macOS version, and display refresh rate; normalized app/game name, PE architecture, and duration; aggregated performance metrics (average FPS, 1% low, P95 frame time, stutters, shader compilations); thermal state, power source, and Low Power Mode; pinned engine build SHAs; and, on errors only, a crash signature hash and redacted log tail.
- **What is never collected:** Personal files, documents, game saves, passwords, session tokens, macOS/Windows usernames, SteamIDs, or IP addresses.
- **Source builds:** When compiled from source without `BLACKWINE_TELEMETRY_URL`, telemetry is disabled. See [`server/telemetry/README.md`](server/telemetry/README.md) for backend details.

## Support BlackWine

BlackWine is free and open source under GPL-3.0, with all features available in every build. The app surfaces the matching support platform automatically by macOS region (Cafecito in Argentina, GitHub Sponsors elsewhere), and both remain accessible in Settings:

- [GitHub Sponsors (`github.com/sponsors/JoseHuertasDev`)](https://github.com/sponsors/JoseHuertasDev) for supporters worldwide
- [Cafecito (`cafecito.app/jhuertasdev`)](https://cafecito.app/jhuertasdev) for supporters in Argentina

## Current Status

- **Native ARM64 Runtime + FEX + Mullion Metal 4:** Built and running without Rosetta 2, including Wine Mono ARM64 (`11.3.0`), Retina 200% DPI, ClearType, Apple Game Mode, `winemac.drv` fixes, orderly Wine process shutdown, HUD-free session metrics (`BLACKWINE_METRICS_OUT`), and launcher URL scheme support (including EA App).
- **macOS App (`app/`):** Written in Swift 6 (`BlackWine.app` + `blackwinectl`) with bilingual EN/ES UI, 3-step onboarding and Terms gate, existing-folder import (`AddExistingGameSheet`), double-click `.exe`/`.msi` installation, PE icon extraction, `~/Applications/BlackWine/` app launchers, crash analysis, runtime downloader, and app updater.
- **Pinned Public Forks ([`sources.lock`](sources.lock)):** All modifications to `mullion`, `wine`, and `fex` live on public branches in [`JoseHuertasDev/mullion`](https://github.com/JoseHuertasDev/mullion) and [`JoseHuertasDev/MetalSharp-Wine`](https://github.com/JoseHuertasDev/MetalSharp-Wine).

## Documentation

| Looking for… | Read |
| --- | --- |
| Repository map | [Tools and directories](tools/README.md#estructura) |
| AI agent guide (`blackwinectl` + MCP) | [BlackWine Agent Skill](skills/blackwine/SKILL.md) |
| Release notes and downloads | [BlackWine releases](https://github.com/JoseHuertasDev/blackwine/releases) |
| Open-source attribution & notices | [app/NOTICE.md](app/NOTICE.md) |
| Pinned commits & forks | [sources.lock](sources.lock) |

## Acknowledgements & Licenses

BlackWine builds directly on the upstream open-source projects listed below and follows their original licenses (full notices in [app/NOTICE.md](app/NOTICE.md)):

- [BlackWine (`JoseHuertasDev/blackwine`)](https://github.com/JoseHuertasDev/blackwine): GNU GPL-3.0-or-later ([app/LICENSE](app/LICENSE))
- [WineHQ](https://www.winehq.org) & [`metalsharp/MetalSharp-Wine`](https://github.com/metalsharp/MetalSharp-Wine) (fork [`JoseHuertasDev/MetalSharp-Wine`](https://github.com/JoseHuertasDev/MetalSharp-Wine)): GNU LGPL-2.1-or-later
- [`FEX-Emu/FEX`](https://github.com/FEX-Emu/FEX) (branch [`blackwine/fex`](https://github.com/JoseHuertasDev/MetalSharp-Wine/tree/blackwine/fex)): MIT
- [`dttdrv/mullion`](https://github.com/dttdrv/mullion) & [`3Shain/dxmt`](https://github.com/3Shain/dxmt) (fork [`JoseHuertasDev/mullion`](https://github.com/JoseHuertasDev/mullion)): GNU LGPL-2.1-or-later / MIT / zlib
- [`FlakeIdea/alloy`](https://github.com/FlakeIdea/alloy): GNU GPL-3.0 / LGPL-2.1-or-later
- [`metalsharp/WineMetalGL`](https://github.com/metalsharp/WineMetalGL): GNU LGPL-3.0
- **Runtime dependencies and toolchains:** [Wine Mono](https://gitlab.winehq.org/mono/wine-mono) (LGPL/MIT/BSD), [AMD FidelityFX SDK headers (`ffx_api`)](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK) (MIT), [GnuTLS](https://www.gnutls.org) (LGPL-2.1+), [FreeType](https://freetype.org) (FTL/GPL-2.0), [SDL2](https://www.libsdl.org) (zlib), [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) (ISC / Apache-2.0 with LLVM Exception), and [LLVM](https://llvm.org) (Apache-2.0 with LLVM Exception).
