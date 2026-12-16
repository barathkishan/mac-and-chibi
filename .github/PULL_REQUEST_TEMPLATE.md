## Summary
Describe what changed and why.

## Architecture & Guardrails Checklist
- [ ] Zero character-specific references in `Sources/Perception/` or `Sources/Brain/`
- [ ] Zero manual behavior modes added to the Menu Bar
- [ ] Zero audio playback APIs added
- [ ] Zero hardcoded `/Users/` paths in code, scripts, or docs

## Verification
- [ ] `make verify` passes locally
- [ ] `./scripts/build_dmg.sh` tested if bundle, plist, icon, or packaging changed
