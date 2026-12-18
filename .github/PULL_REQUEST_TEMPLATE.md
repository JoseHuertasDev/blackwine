## Summary

Describe what changed and why. For performance fixes, include before/after metrics (FPS, frame time, `xctrace` or `.gputrace` notes).

## Checklist

- [ ] `cd app && swift test` passes
- [ ] `zsh tools/cleanroom/check.sh` passes with 0 failures
- [ ] `python3 tools/docs/links.py --map && python3 tools/docs/links.py` passes
- [ ] Code respects clean-room boundaries and open-source licenses (`GPL-3.0` / `LGPL-2.1+` / `MIT`)
- [ ] Updated `sources.lock` if pinning new `wine`, `fex`, or `mullion` commits
