# jbtools

JetBrains IDEs in the Omarchy bar: install, update, launch and remove them, and reopen their recent projects. A small stand-in for the JetBrains Toolbox app, without the account features.

- `src/` is the helper, a Rust CLI that does the work.
- `plugin/` is the bar widget, an Omarchy shell plugin in QML that runs the helper and draws what it reports.

## Install

```bash
./install.sh
omarchy bar put nitori.jbtools --section right
```

`install.sh` builds the helper, copies it to `plugin/bin/jbtools` and links `plugin/` into `~/.config/omarchy/plugins/nitori.jbtools`. Run it again after changing the Rust code.

The plugin folder is a symlink, so the shell does not hot-reload edits to the QML. After changing it, run `omarchy restart shell`.

## Using it

Click the toolbox icon in the bar. Right-click checks for new versions.

| Key | Does |
|-----|------|
| Up / Down | Move through the list |
| Left / Right, `1`, `2` | Switch between Tools and Projects |
| Enter | Launch an installed IDE, install one that isn't, or open a project |
| `u` | Update the IDE under the cursor |
| Delete | Remove the IDE under the cursor (press twice) |
| `c` | Cancel the running install |
| `r` | Check for new versions |

From a keybinding or script: `omarchy-shell jbtools toggle`, `omarchy-shell jbtools page projects`.

## Where things go

| What | Where |
|------|-------|
| IDEs | `~/.local/share/jbtools/apps/<ide>/` |
| Launcher entries | `~/.local/share/applications/jbtools-<ide>.desktop` |
| Cached release feed, downloads in flight | `~/.cache/jbtools/` |

Removing an IDE leaves its own settings in `~/.config/JetBrains/` alone. Recent projects are read from there, for the IDEs jbtools installed.

## The helper

```
jbtools list [--offline]      one JSON object: every IDE, what is installed, what is new
jbtools install <ide>         download, verify the SHA-256, unpack; one JSON event per line
jbtools update <ide>          the same as install
jbtools remove <ide>
jbtools launch <ide>
jbtools projects              one JSON object: recent projects, newest first
jbtools open <ide> <path>
```

Install events look like this:

```json
{"event":"progress","id":"rustrover","phase":"download","done":412000000,"total":1449899454}
{"event":"phase","id":"rustrover","phase":"verify"}
{"event":"progress","id":"rustrover","phase":"unpack","done":900000000,"total":1449899454}
{"event":"done","id":"rustrover","action":"install","version":"2026.3.1.1"}
{"event":"error","id":"rustrover","message":"..."}
```

Downloads come only from `download.jetbrains.com`, and an archive whose checksum does not match is thrown away.

## Not yet

- Updating an IDE while it is running swaps its files underneath it; close it first.
- A cancelled download starts over rather than resuming.
- Only one install runs at a time.
