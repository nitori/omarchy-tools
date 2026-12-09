# omarchy-tools

Plugins for the Omarchy shell, each in its own folder with a QML widget and a small Python helper. Nothing needs building: the helpers only use Python's standard library, which every Omarchy install has.

| Tool | What it does |
|------|--------------|
| [jbtools](jbtools/) | Install, update, launch and remove JetBrains IDEs from the bar, reopen their recent projects, set their JVM options and free the space old versions leave behind. |
| [discord](discord/) | Discord in the bar instead of its tray icon: a red count for mentions and DMs, and the voice state. |

## Install

```bash
./install.sh            # every tool
./install.sh discord    # just one
omarchy restart shell
```

Each tool's `install.sh` runs its tests and links its `plugin/` folder into `~/.config/omarchy/plugins/`. Putting a widget on the bar the first time is a separate step, described in each tool's README.

The plugin folders are symlinks, so the shell does not pick up edits on its own: run `omarchy restart shell` after changing a plugin.

## Tests

```bash
python3 -I -m unittest discover -s jbtools/tests
python3 -I -m unittest discover -s discord/tests
```

`omarchy plugin add <git-url>` installs one plugin per repository, so it does not work with this one; use `install.sh`.
