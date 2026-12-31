# GNOME-Style Window Switcher (`Alt+Tab` / `Super+Tab`) & Floating Auto-Hide Design

**Date:** 2026-12-31
**Branch:** `2026-12-31-window-switcher`
**Status:** Ready for Approval

## Intent & Why

Hyprland currently only binds `Super + Tab` to a blind `cycle_next()` with no visual overlay, and `Alt + Tab` is unbound. Because many everyday apps in this setup open as floating windows (`windowrules.lua`: Nautilus, Loupe, Pavucontrol, FileRoller, Blueman, modals), switching back to a tiled window leaves floating windows sitting on top of the tiled layout.

We want a GNOME-like switching workflow:
- **`Alt + Tab`** — hold-and-release visual switcher for **all individual window instances on the current workspace** (including multiple instances of the same app).
- **`Super + Tab`** — visual **overview across all workspaces** (including hidden floating windows).
- **Tiled-vs-floating rule** — focusing a tiled window keeps the tiled layout clean by stashing floating windows out of the way, while keeping them easy to restore on demand without getting trapped in Hyprland's special workspaces.

## Goals, Non-Goals & Anti-Goals

**Goals:**
- Provide GNOME-like hold-and-release `Alt + Tab` scoped to the current workspace (`hyprshell` `switch` mode with `filter_by: [current_workspace]`), showing every individual window instance on that workspace.
- Provide `Super + Tab` global multi-workspace overview (`hyprshell` `overview` mode) across all workspaces, including hidden floating windows in `special:float-<ws>`.
- Automatically hide non-pinned floating windows on workspace `W` into `special:float-<W>` when a tiled window on `W` gains focus, and automatically restore a hidden floating window back to `W` (closing the special workspace and centering the cursor on it) when it is focused.
- Preserve `follow_mouse = 1` in `.config/hypr/configs/inputs.lua`, keep PiP and polkit auth prompts pinned via `.config/hypr/configs/windowrules.lua`, and avoid hiding portal file pickers.
- Integrate `hyprshell` styling with `wallust` (`dark16` and `light16` palettes via `theme_switch.sh`).
- Document installation (`hyprshell-bin` from AUR) and stow setup in `.config/README.md`.

**Non-Goals:**
- Collapsing multiple instances of the same application into a single grouped app card in `Super + Tab` (`hyprshell` `overview` groups by workspace instead; explicitly accepted).
- Replacing `rofi -show drun` (`Super + A`) with `hyprshell`'s built-in application launcher.
- General-purpose manual minimize/unminimize keybinds for tiled windows (can be added separately later).
- Auto-restoring hidden floating windows when the last tiled window leaves workspace `W` (kept out of v1 to keep the daemon strictly `activewindowv2`-driven and easy to maintain).

**Anti-Goals:**
- Building and maintaining a custom GTK4/Wayland layer-shell GUI overlay from scratch when `hyprshell` already handles hold-and-release natively.
- Using `rofi -show window` with brittle Wayland key-release workarounds.
- Leaving users stranded inside a `special:*` workspace when restoring a hidden floating window.

## Constraints

- **Platform:** Arch Linux, `Hyprland 0.57.2` configured via Lua (`.config/hypr/`), GTK4/Libadwaita installed.
- **Display:** `eDP-1` runs `1920x1200@60` at `scale = 1.2` (`1600x1000` logical pixels); `hyprshell` overlays must fit comfortably within `1600x1000`.
- **Input model:** `.config/hypr/configs/inputs.lua` keeps `follow_mouse = 1` unchanged (hover changes focus). Because `activewindowv2` fires on hover as well as keyboard/click focus, restoring a floating window must move the cursor onto it so the next slight pointer motion does not immediately re-hide it.
- **Hyprland rendering invariant:** Floating windows always render above tiled windows on the same workspace; hiding floating windows behind tiled windows requires moving them to a `special` workspace.
- **Hyprshell filtering invariant:** Windows moved to `special:float-<W>` have workspace `special:float-<W>` rather than `W`, so `hyprshell`'s `filter_by: [current_workspace]` will not list them in `Alt + Tab`; they remain visible and restorable via `Super + Tab` (`overview`).
- **Dotfiles layout:** Subdirectories under `.config/` are linked into `~/.config/` individually; generated `wallust/` color files are gitignored by `**/.config/**/wallust/` (templates under `.config/wallust/templates/` require `git add -f`).
- **Package installation:** Installing `hyprshell-bin` via `yay`/`paru` and symlinking `~/.config/hyprshell` happen on the host outside the sandbox.

## Approaches Considered

1. **`hyprshell` (formerly `hyprswitch`) + lightweight Hyprland IPC daemon — Chosen.**
   - *Pros:* Native GTK4/Wayland hold-and-release `Alt + Tab` + GNOME-style multi-workspace `Super + Tab` overview built specifically for `Hyprland 0.57+`; minimal custom code to maintain; CSS hot-reload works naturally with `wallust`.
   - *Trade-off:* Hidden floating windows in `special:float-<W>` do not appear in `current_workspace`-filtered `Alt + Tab`, only in `Super + Tab` overview; `Super + Tab` groups by workspace rather than collapsing duplicate app instances into one icon. Both trade-offs were explicitly accepted.
2. **Custom script + `rofi -dmenu` — Rejected.**
   - *Pros:* Zero new packages and full control over merging `<W>` + `special:float-<W>` in `Alt + Tab`.
   - *Cons:* Cannot do reliable GNOME-style hold-and-release on Wayland (requires pressing `Enter`).
3. **Custom GTK4 Layer-Shell overlay (Python/PyGObject or Quickshell) — Rejected.**
   - *Pros:* Could combine hold-and-release with custom `<W>` + `special:float-<W>` merging.
   - *Cons:* Higher ongoing maintenance burden for a custom GUI daemon compared to `hyprshell`.

## Decided Design

### 1. `hyprshell` Setup & Keybindings

- **Package:** `hyprshell-bin` (AUR; fallback `hyprshell`), documented in `.config/README.md` alongside stow/symlink instructions for `.config/hyprshell`.
- **Configuration (`.config/hyprshell/config.ron`):**
  - Generate the baseline via `hyprshell config generate` once installed to match the exact schema version of the installed package, then configure:
    - **`windows.switch` (`Alt + Tab`):** `modifier: "alt"`, `filter_by: [current_workspace]`, MRU ordering, hold-and-release behavior (`Shift + Tab` reverse, `Esc` cancel). Shows all individual window instances on the active workspace.
    - **`windows.overview` (`Super + Tab`):** `modifier: "super"`, `key: "tab"`, showing all workspaces across monitors including `special:float-*` workspaces so hidden floating windows are always discoverable and selectable. Keep `hyprshell`'s app launcher disabled (or minimal/non-intrusive) so `Super + A` (`rofi`) remains the primary app launcher.
- **Hyprland integration:**
  - `.config/hypr/configs/keybindings.lua`: remove `hl.bind(mainMod .. " + Tab", hl.dsp.window.cycle_next())` (and the obsolete commented `Super + Tab` block) so `hyprshell` manages `Alt + Tab` and `Super + Tab` without bind collisions.
  - `.config/hypr/configs/windowrules.lua`: add `float = true, pin = true` rules for Picture-in-Picture windows (`title` matching `Picture-in-Picture`) and `hyprpolkitagent` (`class` matching `hyprpolkitagent`), so they remain visible across workspaces and are automatically exempted by Rule 1's `pinned == false` check. *(Design call: `pin = true` is ideal for PiP and polkit auth prompts since sticky-across-workspaces behavior is useful there, whereas `xdg-desktop-portal*` file pickers are exempted by class in `float-manager.py` instead of pinned so they stay bound to their workspace.)*
  - `.config/hypr/configs/inputs.lua`: untouched (`follow_mouse = 1` preserved).
  - `.config/hypr/configs/autostarts.lua`: start `hyprshell run` on `hyprland.start`.
  - `.config/hypr/scripts/refresh.sh`: do **not** kill/restart `hyprshell` on theme refresh unless needed — `hyprshell` hot-reloads `styles.css` automatically when `wallust` writes updated colors.

### 2. Wallust Theming for `hyprshell`

- Add `.config/wallust/templates/colors-hyprshell.css` and a `hyprshell` target (`~/.config/hyprshell/wallust/colors-hyprshell.css`) in `.config/wallust/wallust.toml`.
- Add `.config/hyprshell/styles.css` importing `wallust/colors-hyprshell.css` (plus a generated initial fallback file so `hyprshell` starts cleanly before the next `wallust` run).
- Ensure good contrast in both `dark16` and `light16` palettes (switched by `theme_switch.sh`), avoiding dark-on-dark active highlights in light mode.

### 3. Floating Auto-Hide & Auto-Restore IPC Daemon (`.config/hypr/scripts/float-manager.py`)

A small, self-contained background daemon (Python 3 stdlib: `socket`, `json`, `subprocess`, `os`, `time` — zero extra dependencies) started from `.config/hypr/configs/autostarts.lua` with a single-instance guard (PID/lockfile or replacing an older instance on restart).

It connects to Hyprland's event socket (`$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock`) and reacts to `activewindowv2>><addr>`:

- **Rule 1 — Tiled window focused on regular workspace `W` (`workspace.id > 0`):**
  1. Inspect `hyprctl clients -j` to identify the focused client `C` matching `<addr>`.
  2. Proceed only if `C` exists, `C.floating == false`, and `C.workspace.id > 0`.
  3. Find all other clients `F` where `F.floating == true`, `F.workspace.id == C.workspace.id`, `F.pinned == false`, `F.mapped == true`, and `F.class` is not in the portal exemption list (`xdg-desktop-portal*`).
  4. Move all such `F` silently to `special:float-<W>` via a single `hyprctl --batch` command:
     `dispatch movetoworkspacesilent special:float-<W>,address:<F.address>`
  5. Do not touch `pinned` floating windows (PiP, `hyprpolkitagent`), exempted portal dialogs, or unrelated `special:*` workspaces.
  6. Keep hidden floating windows in `special:float-<W>` even if the last tiled window on `W` closes or moves away (no extra lifecycle hooks needed; user restores via `Super + Tab`).

- **Rule 2 — Hidden floating window focused inside `special:float-<W>`:**
  1. If the focused client `C` has `C.workspace.name` matching `^special:float-(\d+)$` (capturing regular workspace ID `W`):
  2. Move `C` silently back to workspace `W`: `dispatch movetoworkspacesilent <W>,address:<C.address>`.
  3. Check `hyprctl monitors -j` — if any monitor currently has `specialWorkspace.name == "special:float-<W>"`, close it (`dispatch togglespecialworkspace float-<W>`) so the special workspace never stays stuck open.
  4. Switch to workspace `W` (if not already active), focus + raise `C`, and warp the cursor to the center of `C` (`at[0] + size[0]/2`, `at[1] + size[1]/2`) via `dispatch movecursor <x> <y>` so `follow_mouse = 1` does not immediately re-focus a tiled window behind `C` and re-hide it:
     `dispatch workspace <W>; dispatch focuswindow address:<C.address>; dispatch alterzorder top,address:<C.address>; dispatch movecursor <cx> <cy>`.

- **Rule 3 — Loop / Race Protection & Lifecycle:**
  - Ignore empty `activewindowv2>>` events (e.g., while `hyprshell` overlay or empty workspace has focus).
  - Track in-flight dispatches / recent restored addresses (short suppression window, e.g., ~200 ms) so intermediate `activewindowv2` events emitted by our own `movetoworkspacesilent` / `togglespecialworkspace` calls do not immediately re-hide a just-restored floating window or ping-pong focus.
  - Never modify windows on special workspaces whose name does not match `^special:float-(\d+)$`.
  - Exit cleanly on Hyprland shutdown (socket EOF) and stop cleanly from `hyprland.shutdown` in `autostarts.lua` (or PID cleanup).

- **Rule 4 — Fullscreen Windows:**
  - Rely on Hyprland + `hyprshell`'s default GNOME-like focus behavior when switching to another window on a workspace containing a fullscreen window. If live testing shows focus stays trapped under a fullscreen window when restoring a floating window from `special:float-<W>`, add a targeted `fullscreenstate` check in Rule 2.

## Verification Strategy

- **Automated tests for `float-manager.py`:** Pure-logic unit tests covering:
  - Tiled focus hides non-pinned floating windows on the same workspace into `special:float-<W>` and preserves `pinned` windows, `xdg-desktop-portal*` dialogs, and other workspaces.
  - Focusing a window in `special:float-<W>` restores it to `W`, closes the open special workspace, focuses/raises it, and emits `movecursor` to the window's center.
  - Unrelated `special:*` workspaces, empty addresses, and in-flight/re-entrant events are ignored without loops.
- **Live verification on Hyprland:**
  - `Alt + Tab` hold-and-release cycles all instances on the current workspace (e.g., 2 terminals + 1 browser); `Shift + Tab` reverses; `Esc` cancels.
  - `Super + Tab` opens multi-workspace overview showing all workspaces and `special:float-<W>`.
  - Opening Nautilus (floating) over tiled windows, then switching to a tiled window hides Nautilus; selecting Nautilus in `Super + Tab` restores it to its original workspace without leaving `special:float-<W>` open.
  - Switching Dark/Light via `theme_switch.sh` hot-reloads `hyprshell` colors cleanly with readable contrast.

## Left to the Builder

- Exact `hyprshell` `config.ron` schema version and field names (generated via `hyprshell config generate` against the installed `hyprshell-bin` version, including verifying exact flag/option for showing special workspaces in `overview`).
- Exact CSS selectors, scale, padding, and `items_per_row` tuning in `.config/hyprshell/styles.css` to fit cleanly within `1600x1000` logical pixels.
- Exact lockfile path and suppression window duration in `float-manager.py`, plus whether `float-manager.py` uses `hyprctl --batch` subprocess calls or direct `.socket.sock` commands.
