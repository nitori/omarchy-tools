# discord

Discord in the Omarchy bar, in place of its own tray icon:

- a red count for mentions and unread DMs, which Discord on Linux otherwise only sends to a taskbar Omarchy does not have,
- a small dot for other unread messages, if Discord's *Enable unread message badge* is on,
- the voice state: a headset in a call, a speaking figure while you talk, and a red microphone or headphones when muted or deafened.

It only appears while Discord runs.

## Install

```bash
omarchy plugin add https://github.com/nitori/omarchy-discord
omarchy bar put nitori.discord --after omarchy.tray
omarchy bar set omarchy.tray hidden '["discord_status_icon_1"]' --json
```

The last `bar set` hides Discord's own tray icon. The widget still uses it for clicks and the menu, so leave Discord's tray icon on in Discord. To get it back: `omarchy bar set omarchy.tray hidden '[]' --json`. `omarchy plugin update` brings the widget up to date later.

This repository is published from the `discord/plugin` folder of [omarchy-tools](https://github.com/nitori/omarchy-tools), where the tests live and changes are made. Working from a clone of that, `discord/install.sh` links the plugin into `~/.config/omarchy/plugins/nitori.discord` instead; the shell does not hot-reload a linked plugin, so run `omarchy restart shell` after changing it.

## Using it

| | Does |
|---|---|
| Click | Open Discord |
| Right-click | Discord's own tray menu (mute, deafen, quit…) |
| Middle-click | Mute or unmute, in a call |

## How it knows

Discord tells the desktop about mentions and DMs only through the Unity launcher badge (`com.canonical.Unity.LauncherEntry`), and about everything else only by swapping its tray picture, without saying what the picture means. `bin/discord-watch` listens to both on the session bus and prints a JSON line when something changes:

```json
{"count": 3}
{"icon": "muted"}
```

The icon is one of `plain`, `unread`, `connected`, `speaking`, `muted`, `deafened` and `unknown`. It is found by comparing the tray picture with the tray images in Discord's own install, with a guess from the colours if none matches (after a Discord redesign, say).

The helper only needs Python's standard library and `busctl`.

## Limits

- Discord only sends the count when it changes. After a shell restart the widget shows none until the next mention or until you read them.
- In a call, Discord's voice pictures replace the unread one, so the unread dot cannot show then. The count still does.
- Middle-click mutes through Discord's menu, taking its first checkbox entry to be Mute.
