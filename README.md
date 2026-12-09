# omarchy-tools

Plugins for the Omarchy shell, each in its own folder with a QML widget and a small Python helper. Nothing needs building: the helpers only use Python's standard library, which every Omarchy install has.

| Tool | What it does |
|------|--------------|
| [jbtools](jbtools/plugin/README.md) | Install, update, launch and remove JetBrains IDEs from the bar, reopen their recent projects, set their JVM options and free the space old versions leave behind. |
| [discord](discord/plugin/README.md) | Discord in the bar instead of its tray icon: a red count for mentions and DMs, and the voice state. |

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

## Published plugins

`omarchy plugin add` wants one plugin per repository, so on every push to `main` a GitHub Action ([publish.yml](.github/workflows/publish.yml)) runs the tests and publishes each tool's `plugin/` folder, with its history, to a repository of its own:

| Tool | Install with |
|------|--------------|
| jbtools | `omarchy plugin add https://github.com/nitori/omarchy-jbtools` |
| discord | `omarchy plugin add https://github.com/nitori/omarchy-discord` |

Those repositories are written by the Action only: change things here. It pushes with a deploy key per repository (write access to that one repository), kept as the secrets `DEPLOY_KEY_JBTOOLS` and `DEPLOY_KEY_DISCORD`.
