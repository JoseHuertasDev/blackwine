# Security Policy

## Reporting a Vulnerability

If you find a security issue in `BlackWine.app`, `blackwinectl`, packaging scripts, or the telemetry worker, report it privately through [GitHub Security Advisories](https://github.com/JoseHuertasDev/blackwine/security/advisories/new) instead of opening a public issue.

Include:
- macOS version and Apple Silicon model
- Component affected (`BlackwineCore`, `BlackwineApp`, `scripts/`, or `server/telemetry/`)
- Steps to reproduce or proof of concept

## Clean-Room & Licensing Boundary

BlackWine maintains a strict clean-room policy (see [`docs/adr/0001-arquitectura-wine-arm64-fex.md`](../docs/adr/0001-arquitectura-wine-arm64-fex.md)) under GPL-3.0, LGPL-2.1+, LGPL-3.0, and MIT. Never submit code, headers, or symbols derived from proprietary Apple software (such as `D3DMetal.framework`) or closed-source translators.
