# Installing this Herdr layout for someone

When someone gives you this repository URL and asks to install the layout, execute the installer on **their Mac**. A cloud-only checkout cannot modify a Mac to which it has no connection.

1. Use the person’s existing access to the private repository. Clone it to a new directory or use a downloaded, extracted ZIP. If the default branch contains only the release pointer, check out `layout-v1` in your new clone.
2. Read [the recipe](RECIPE.md), the layout JSON, the board mod, the packaged shortcuts and [the installer](install.sh). Tell the person the board reads Herdr terminal records and runs read-only Git commands on the host of each agent, including connected remote workspaces.
3. From the package directory run `/bin/bash install.sh`. The script discovers Herdr, starts it if needed, handles name collisions, validates the board, merges shortcuts and activates the layout. Use the person’s existing `HERDR_APP_HOME` when one is set.
4. Confirm the installer printed “Liquid Glass is active” and the selected name. If the CLI is on PATH, `herdr-app status` also reports the active layout and errors. The app bundle’s `Contents/MacOS/Herdr` executable accepts the same command.

The distributed files live in `layouts/`, `mods/agent-board/` and `keys.json`. The recipe and screenshots are documentation; the installer leaves them in the checkout.

## Updating the single-file download

The script’s footer contains a gzip archive of those same seven files. After changing one, stage the source files and rebuild the footer from the Git index on macOS:

```sh
assets=(keys.json layouts/liquid-glass.{json,svg} mods/agent-board/{mod.json,main.js,data.js,projects.js})
git add -- "${assets[@]}"
(
  set -e
  set -o pipefail
  sed '/^# BEGIN EMBEDDED LAYOUT$/,$d' install.sh
  printf '%s\n' '# BEGIN EMBEDDED LAYOUT'
  git archive --format=tar.gz --mtime=2000-01-01T00:00:00Z "$(git write-tree)" -- "${assets[@]}" |
    /usr/bin/base64 -b 76 | sed 's/^/# /'
) > install.sh.new && chmod +x install.sh.new && mv install.sh.new install.sh
```
