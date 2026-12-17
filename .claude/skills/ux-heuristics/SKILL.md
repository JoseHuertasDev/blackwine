---
name: ux-heuristics
description: Audit and improve desktop/web UI & UX using Nielsen's 10 usability heuristics, Steve Krug's scanning/clarity principles, and macOS desktop launcher guidelines (empty states, single-item edge cases, optical scale, hierarchy, and zero redundancy). Use when reviewing screenshots, diagnosing cluttered interfaces, or validating UX changes.
---

# UX Heuristics & Desktop Launcher Audit

Evaluate interfaces objectively by walking real user states and scoring concrete friction—never just visual style.

## Core Principles

1. **Don't Make Me Think (Krug):** Every primary action, label, and state must be self-evident in under 1 second of scanning.
2. **Zero Redundancy:** Never show the same item twice simultaneously (e.g., a Hero banner duplicating the only card below it) or two competing primary CTAs for the same action (e.g., toolbar `+` and an inline `+ Instalar` button).
3. **Proportional Optical Weight:** Icons and primary subjects must anchor their container (~55–65% of the artwork frame height), never a tiny icon floating in a large dead rectangle.
4. **End-User Language Only:** Hide implementation terms (`ARM64`, `Wine`, `FEX`, `Metal 4`, `MetalFX`, internal profile names) from primary surfaces; expose only what helps the user open, organize, or troubleshoot when needed.
5. **Audit All Edge States:** Always verify **0 items (empty)**, **1 item (single-item)**, **many items**, **active/running**, and **error/disconnected** states.

## Severity Scale

- **4 — Catastrophic:** Blocks the core task or misleads the user into wrong behavior.
- **3 — Major:** Duplicate elements, broken optical hierarchy, confusing labels/toggles, or heavy friction.
- **2 — Minor:** Mild visual noise, redundant helper copy, or over-assertive selection borders.
- **1 — Cosmetic:** Small spacing, contrast, or alignment polish.

## macOS App & Game Launcher Checklist

- **Hierarchy:** One clear title per view; hide onboarding instructions once the library is populated.
- **Single-Item State:** Must look balanced and intentional—never duplicate the item across Hero + Grid, and never stretch a single row/banner across the entire window with empty dead space.
- **Artwork & Color Harmony:** Derive card backdrops from the item's own icon/artwork (e.g., blurred scaled icon behind crisp foreground icon) rather than clashing fixed accent colors.
- **Selection vs. Alert:** Reserve saturated warm/red borders for destructive or error states; keep selection subtle and native (specular border + soft elevation).
- **Zero-Friction Defaults:** Ship optimal runtime defaults out of the box so primary views don't force users to interpret technical performance switches.
