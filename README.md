# Omatuck

A dock for [Omarchy](https://omarchy.org) that tucks away — macOS-style
magnification, minimized windows as tiles at the end of the dock, and a
settings card for everything.

## Features

- **Minimized-window tiles** — minimized windows appear past a divider at
  the end of the dock, newest first. Click to restore, right-click for
  Restore / Close Window. Powered by Hyprland window tags, so every
  minimize path is covered (SUPER+M, titlebar button, `dockctl`, dock Hide).
- **Hover magnification** — icons swell under the pointer on the same curve,
  icons and tiles together. Strength and speed are one slider.
- **Settings card** — right-click the apps button for position, auto-hide,
  icon style (Original / Monochrome with White / Theme / Custom tint),
  icon size, tile size, animation strength, and title visibility. Changes
  apply live and persist to `shell.json`.
- **Running indicators, window list, pin/unpin, drag to reorder** — the
  full dock experience, plus per-app window lists on right-click.

## Install

```bash
omarchy plugin add https://github.com/asfandsaleem/omatuck.git --enable
```

Then disable the built-in dock if you want only one:

```bash
omarchy plugin disable omarchy.dock
```

Configure from the dock itself: right-click the apps (grid) button.

## Uninstall

```bash
omarchy plugin remove omatuck
```

Because Omatuck is a clone of `omarchy.dock`, removing it automatically
re-enables the built-in dock — your desktop goes back to stock.

## Requirements

- Omarchy Quattro (Hyprland + Quickshell)
- `jq` (used by the bundled `dock-config` helper for settings writes)

## Settings

Everything lives under `"dock"` in `~/.config/omarchy/shell.json`, or use
the in-dock card. Tile-specific keys live under `"dock": { "tiles": { … } }`;
`dock-config <key> [value]` in this directory reads/writes them.

## Development

```bash
node --test DockModel.test.js   # model unit tests
```

The plugin hot-reloads on file changes. For a clean reload, restart the
shell (`killall omarchy-shell` — it respawns).
