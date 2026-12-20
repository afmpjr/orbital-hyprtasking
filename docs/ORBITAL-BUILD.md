# Orbital Hyprtasking — Deterministic Build & Rebuild Guide

This fork (`afmpjr/orbital-hyprtasking`, BSD-3-Clause) tracks `raybbian/hyprtasking` and provides a deterministic Meson/Ninja build workflow without `hyprpm`.

## Verified Baseline (`Hyprland 0.57.2`)

- **Upstream HEAD:** `ad97f08` (includes PR `#140` `04d2365` for Hyprland `0.57` API compatibility).
- **Version Compat Header:** `meson.build` generates `build/hyprland-version-compat.hpp` from `src/hyprland-version-compat.hpp.in` using live `pkg-config` versions (`aquamarine`, `hyprutils`, `hyprcursor`, `hyprgraphics`, `hyprlang`) while keeping `GIT_COMMIT_HASH` from `<hyprland/src/version.h>`.
- **Verified ABI String (`0.57.2`):**
  `11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947_aq_0.16_hu_0.14_hg_0.7_hc_0.1_hlg_0.6`

## Clean Build & User-Local Install

Run without `sudo`. By default, `scripts/build.sh` wipes `./build`, validates `pkg-config` and the Hyprland ABI hash, compiles with Meson/Ninja, and installs atomically to `~/.local/share/orbital-hyprtasking/libhyprtasking.so` without loading the plugin into a running compositor:

```bash
bash scripts/build.sh
```

Useful options:

```bash
bash scripts/build.sh --check-only      # Validate toolchain, pkg-config, and ABI only
bash scripts/build.sh --incremental     # Reuse ./build instead of wiping it
bash scripts/build.sh --strict-live-abi # Fail if live hyprctl ABI != header ABI
```

## Rebuild After `pacman -Syu`

Whenever `pacman -Syu` upgrades `hyprland` or any Hyprland core library (`aquamarine`, `hyprutils`, `hyprcursor`, `hyprgraphics`, `hyprlang`), rebuild cleanly from this repository before loading the plugin in the new Hyprland session:

```bash
cd /mnt/dados/projects/orbital-hyprtasking && bash scripts/build.sh
```

> **Note:** If you run `scripts/build.sh` right after `pacman -Syu` while still inside the pre-upgrade Hyprland session, the script will warn that the live compositor ABI differs from the newly installed headers. Restart Hyprland (log out/in or reboot) before loading the new `.so`.

## Syncing Upstream Updates

```bash
git fetch upstream
git rebase upstream/main   # or merge into your tracking branch
bash scripts/build.sh
```

## Known Risks & Mitigations

1. **Compositor ABI Drift (`pacman -Syu`):** `PLUGIN_INIT` calls `fail_exit` if `__hyprland_api_get_hash() != __hyprland_api_get_client_hash()`. Always run `bash scripts/build.sh` cleanly (without `--incremental`) after Hyprland/library upgrades so `hyprland-version-compat.hpp` and `GIT_COMMIT_HASH` are regenerated.
2. **Upstream `hyprpm.toml` Pin Lag:** Upstream `commit_pins` stops at `v0.57.0` (`1e812c92`), before PR `#140`. Building directly from the fork with `scripts/build.sh` avoids `hyprpm` pin mismatch.
3. **Header / Tooling Prerequisites:** Requires `/usr/include/hyprland/src/version.h`, `<lua.hpp>` (upstream issue `#120`), `meson`, `ninja`, `pkg-config`, `c++` (C++23), `nm`, and `sha256sum`.
4. **Runtime Caveats in Upstream C++:** Multi-monitor `toggle all` (`#85`), `jump` reopen state (`#139`), `linear` narrow/scaled viewport overflow (`#152`), `linear` flicker/opaque `bg_color` (`#153`), and default `gestures:enabled = 1` collisions must be mitigated in the Orbital Hyprland Lua configuration (separate repo/card).
