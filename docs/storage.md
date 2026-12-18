# Storage and settings

Everything Tocsin keeps lives in one folder, `~/Library/Application Support/Tocsin/` (SPEC 11):

| Path | What it is | Written by |
| --- | --- | --- |
| `settings.json` | The settings below. | the app |
| `allowlist.json` | The "always allow" entries (SPEC 6). | the app |
| `rules.json` | Your rules, when you changed them ([format](rules-format.md)). Without it, the defaults apply. | the app |
| `logs/2026-12/2026-12-18/…` | The journals, one folder per day inside its month, past days possibly gzipped ([format](log-format.md)). | the hook writes, the app reads, compresses and deletes |
| `pending/` | Red calls handed back to Claude Code's prompt, until the terminal's answer is known ([hook](hook.md)). | the hook |
| `tocsin.sock` | The socket between the hook and the app. | the app |
| `app.lock` | Held by the running app, so a second copy shows the first one's window and quits. It holds the app's process id. | the app |
| `bin/tocsin-hook`, `bin/tocsin-unhook` | The hook and the emergency exit. | `make install` |

The folders are created readable by you only (`0700`), and the files `0600`.

## How files are read and written

The hook reads `settings.json`, `allowlist.json` and `rules.json` on every call, so it works when the app is closed. Only the app writes them, and always atomically: the new content goes to a temporary file in the same folder, is flushed to disk, then renamed over the old file. A reader sees the old file or the new one, never half of one. A symlink in place of one of these files is replaced by the file, not followed.

Reading never fails:

- a missing file gives the defaults: the compiled-in [`Data/settings.json`](../Data/settings.json) and [`Data/rules.json`](../Data/rules.json), and an empty allowlist;
- a damaged file (not JSON, the wrong shape, an invalid rule, over 8 MB) gives the same defaults, and the problem is reported so the app can tell you. The file is left on disk as it is, so you can fix it;
- for `allowlist.json`, the fallback is an empty list, so commands you had allowed turn red again rather than the other way round.

A rules file is checked in full before the app writes it, so the hook never meets a file it would refuse. "Reset to defaults" removes `rules.json`.

## settings.json

Any key can be left out: it then takes its default. A value of the wrong type, or an unknown choice, also takes its default, and the rest of the file still applies. Numbers outside their range are brought back to the nearest bound. Unknown keys are ignored.

```json
{
  "version": 1,
  "language": null,
  "onboarding_completed": false,
  "launch_at_login": true,
  "dock_icon": true,
  "desktop_icon": true,
  "desktop_icon_position": null,
  "menu_bar_icon": false,
  "red_sound": false,
  "protections_off": false,
  "banners": {
    "yellow_seconds": 5,
    "orange_seconds": 5,
    "red_timeout_seconds": 120,
    "max_visible": 3,
    "position": "top-right",
    "custom_origin": null,
    "screen": null,
    "width": 380,
    "height": 96,
    "colors": { "red": "#E5484D", "orange": "#F76B15", "yellow": "#FFC53D" }
  },
  "logs": {
    "retention": { "value": 6, "unit": "months" },
    "compress": false,
    "compress_after": { "value": 7, "unit": "days" }
  }
}
```

| Key | Meaning | Values |
| --- | --- | --- |
| `language` | Interface language; null until chosen at first launch. | `en`, `fr`, null |
| `onboarding_completed` | Whether the first-launch screens were completed. | boolean |
| `launch_at_login` | Start Tocsin when you log in. | boolean |
| `dock_icon`, `desktop_icon`, `menu_bar_icon` | Where Tocsin shows itself (SPEC 8). | boolean |
| `desktop_icon_position` | Where you dragged the desktop icon, in screen points; null for the default place. | `{ "x", "y" }`, null |
| `red_sound` | Play a sound for red banners. | boolean |
| `protections_off` | Red calls no longer block: they get a banner as long as a yellow one, and are logged with the decision source `protections-off`. Tool protection still blocks. Off by default. | boolean |
| `banners.yellow_seconds`, `banners.orange_seconds` | How long yellow and orange banners stay; 0 keeps them until closed. | 0 to 3600 |
| `banners.red_timeout_seconds` | How long a red command waits for your decision before falling back to the terminal prompt; 0 means as long as possible (just under the 24 h hook timeout). | 0 to 86340 |
| `banners.max_visible` | Banners shown at once; the others wait, counted below them. | 1 to 20 |
| `banners.position` | Where banners appear. | `top-left`, `top-center`, `top-right`, `bottom-left`, `bottom-center`, `bottom-right`, `custom` |
| `banners.custom_origin` | For `custom`: the banner's top-left corner, as a fraction of the screen's visible area. | `{ "x", "y" }` from 0 to 1, null |
| `banners.screen` | The screen's name; null for the main screen. | string, null |
| `banners.width`, `banners.height` | Banner size in points. | 240 to 1200, 60 to 600 |
| `banners.colors` | One color per level. | `#RRGGBB` |
| `logs.retention` | How long journals are kept: a day goes once it ended longer ago than this. An older file's `retention_months` is read when this key is missing. | `{ "value": 1 to 120, "unit": "hours", "days", "weeks", "months" }` |
| `logs.compress` | Compress past days' journals with gzip. | boolean |
| `logs.compress_after` | How long after a day ended its journals are compressed. Must be surely shorter than the retention (a month counts as 28 to 31 days), else compression stays off. | as `logs.retention` |
