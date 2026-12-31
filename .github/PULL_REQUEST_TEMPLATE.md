## Summary

Describe what changed and why. For performance fixes, include before/after metrics (FPS, frame time, `xctrace` or `.gputrace` notes).

## Checklist

- [ ] `zsh scripts/signoff.sh` passes locally and posts the `signoff` commit status on the latest pushed commit (runs cleanroom, docs map/links/tests, script tests, telemetry worker tests, and `swift test`)
- [ ] Code respects clean-room boundaries and open-source licenses (`GPL-3.0` / `LGPL-2.1+` / `MIT`)
- [ ] Updated `sources.lock` if pinning new `wine`, `fex`, `mullion`, or `alloy` commits
