# AGENTS.md

Guidance for coding agents working in this repository.

## Project

A native macOS 26+ Swift launcher (SwiftUI + AppKit) for AzurLaneAutoScript (ALAS).
Swift sources live in `Sources/AlasCore` and `Sources/AlasApp`; the local FastAPI +
SSE bridge lives in `bridge/alas_bridge`; every change to upstream ALAS ships as a
patch in `patches/` listed in `patches/manifest.json`. The legacy Tauri shell
(`src/`, `ui/`, `assets/patches/`, `Cargo.toml`) is kept until the observation
window ends — do not extend it.

## Commands

```bash
# Swift
swift test

# Bridge + patches (Python via uv)
cd python-env && uv sync --frozen
uv run --project python-env --frozen ruff check bridge/
uv run --project python-env --frozen pyright bridge/
uv run --project python-env --frozen pytest bridge/tests/ -q

# Gates
scripts/verify_patches.sh                                 # patches apply & import on clean upstream
bash scripts/phase0_gate.sh                               # full Phase 0 gate (clone upstream + patches + smoke + bridge tests)
python3 scripts/check_readmes.py                          # README links, anchors, bilingual alignment
python3 scripts/check_localization.py <derived-data-dir>  # string catalog drift (CI: build/ci-derived)

# Build / install (never touches /Applications/AzurLaneAutoScript.app)
scripts/build_install_mac.sh --dev --no-install
scripts/build_install_mac.sh --release
scripts/migrate_from_legacy.sh --dry-run
```

## Rules

- **Upstream changes only through `patches/`**: add `patches/NNN-topic.patch`,
  register it in `patches/manifest.json`, and never hand-edit `upstream/` or the
  runtime tree — sync resets them. Run `scripts/verify_patches.sh` after any patch change.
- **Keep the READMEs aligned**: `README.md` and `README_en.md` must keep a
  heading-for-heading structure; update both in the same change and run
  `python3 scripts/check_readmes.py`. The CI `docs` job also runs cspell over both
  READMEs and this file — add new project names to `.cspell.json` if needed.
- **Localization is gated**: user-visible SwiftUI strings are keyed in
  `Sources/AlasApp/Localizable.xcstrings` (zh-Hans / zh-Hant / ja). When adding
  interface text, update the catalog and keep `scripts/check_localization.py` green.
