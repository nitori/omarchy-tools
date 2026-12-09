# jbtools

JetBrains IDEs in the Omarchy bar: install, update, launch and remove them, see which are running, reopen their recent projects, set their JVM options, and free the space old versions leave behind. A small stand-in for the JetBrains Toolbox app, without the account features.

- `Panel.qml` is the bar widget, an Omarchy shell plugin that runs the helper and draws what it reports.
- `bin/jbtools` is the helper, a Python script (standard library only) that does the work. Nothing needs building.

## Install

```bash
omarchy plugin add https://github.com/nitori/omarchy-jbtools --enable
```

`omarchy plugin update` brings it up to date later.

This repository is published from the `jbtools/plugin` folder of [omarchy-tools](https://github.com/nitori/omarchy-tools), where the tests live and changes are made. Working from a clone of that, `jbtools/install.sh` links the plugin into `~/.config/omarchy/plugins/nitori.jbtools` instead; the shell does not hot-reload a linked plugin, so run `omarchy restart shell` after changing it.

## Using it

Click the toolbox icon in the bar. Right-click checks for new versions.

- **Tools** lists the IDEs. A dot marks one that is running: clicking it brings its window to the front, and it cannot be updated or removed until it is closed.
- **Projects** lists what the installed IDEs opened last.
- **Settings** sets the maximum memory for all IDEs or for one, opens the full list of JVM options in your editor (the pencil), and frees the caches and plugins of older versions.

| Key | Does |
|-----|------|
| Up / Down | Move through the list |
| Left / Right, `1`, `2`, `3` | Switch between Tools, Projects and Settings |
| Enter | Launch an installed IDE, install one that isn't, or open a project |
| `u` | Update the IDE under the cursor |
| Delete | Remove the IDE under the cursor (press twice) |
| `c` | Cancel the running install |
| `r` | Check for new versions |

From a keybinding or script: `omarchy-shell jbtools toggle`, `omarchy-shell jbtools page projects` (or `tools`, `settings`).

## Where things go

| What | Where |
|------|-------|
| IDEs | `~/.local/share/jbtools/apps/<ide>/` |
| Launcher entries | `~/.local/share/applications/jbtools-<ide>.desktop` |
| Cached release feed, downloads in flight | `~/.cache/jbtools/` |
| JVM options | `~/.config/jbtools/vmoptions/default.vmoptions` and `<ide>.vmoptions` |

Removing an IDE leaves its own settings in `~/.config/JetBrains/` alone. Recent projects are read from there, for the IDEs jbtools installed.

## JVM options

One option per line, as in any `.vmoptions` file. An IDE's own file wins over `default.vmoptions` for the same setting. jbtools writes the result as a marked block at the end of the IDE's own options file (`~/.config/JetBrains/RustRover2026.3/rustrover64.vmoptions`) and leaves the rest of that file alone. They take effect the next time the IDE starts.

For an IDE that has never been started the options wait: creating its settings folder early would stop it from offering to import settings from the previous version.

## Cleaning up

Each major version of an IDE keeps its own caches (`~/.cache/JetBrains/`) and plugins (`~/.local/share/JetBrains/`), and the old ones stay after an upgrade. `clean` removes those of versions older than the installed one. It never touches the settings in `~/.config/JetBrains/`, and it frees nothing until the installed version has been started once, so that version can still import settings and plugins from the old one.

## The helper

```
jbtools list [--offline]      one JSON object: every IDE, what is installed, what is new
jbtools install <ide>         download, verify the SHA-256, unpack; one JSON event per line
jbtools update <ide>          the same as install
jbtools remove <ide>
jbtools launch <ide>
jbtools projects              one JSON object: recent projects, newest first
jbtools open <ide> <path>
jbtools clean [--dry-run]     free old versions' caches and plugins, or only report them
jbtools vmoptions show        one JSON object: the heap and option count per scope
jbtools vmoptions heap <default|ide> <size|none>     such as 4g or 2048m
jbtools vmoptions edit <default|ide>                 open the options file in the editor
jbtools vmoptions apply       write the options into each IDE's own file
```

Install events look like this:

```json
{"event":"progress","id":"rustrover","phase":"download","done":412000000,"total":1449899454}
{"event":"phase","id":"rustrover","phase":"verify"}
{"event":"progress","id":"rustrover","phase":"unpack","done":900000000,"total":1449899454}
{"event":"done","id":"rustrover","action":"install","version":"2026.3.1.1"}
{"event":"error","id":"rustrover","message":"..."}
```

Downloads come only from `download.jetbrains.com`, an archive whose checksum does not match is thrown away, and unpacking refuses entries that would land outside the IDE's folder.

## Not yet

- The Settings tab is mouse only; the keyboard cursor covers Tools and Projects.
- Focusing a running IDE's window works on Hyprland only; elsewhere the launcher is run again.
- Caches of an IDE that was removed are not cleaned up.
- A cancelled download starts over rather than resuming.
- Only one install runs at a time.
