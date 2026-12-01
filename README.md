# Liquid Glass for Herdr

A macOS workspace with a glass sidebar, rounded terminal panes and a project-aware agent board above the active terminal. Toggle the board with **⌘B**, see who needs input, then jump straight into an agent’s terminal.

![Liquid Glass in Herdr with a three-column agent board and sample projects](preview.png)

## Install on your Mac

You need Herdr.app and access to this private repository. Both installation paths use the same script.

### With an agent

Send your local coding agent the repository URL and say “Install this Herdr layout on my Mac.” The agent needs access to the repository and your Mac. [Repository URL](https://github.com/F4llen4ngel/herdr-10x-engineer) · [Agent instructions](AGENTS.md)

### Without an agent

Open the installer on GitHub and choose **Download raw file**. Then run the command below in Terminal. [Download install.sh](install.sh)

```sh
bash "$HOME/Downloads/install.sh"
```

The single file includes the layout and board. Once downloaded, it installs offline with macOS tools and Herdr, including when Herdr has never been opened. If you prefer a ZIP or Git checkout, run `bash install.sh` from its extracted or cloned folder.

The installer opens Herdr, checks the board, merges the layout’s shortcuts, and switches the window to Liquid Glass. It reuses matching files on repeat installs. If another layout, mod, or layout-specific shortcut uses the same name differently, it chooses a suffix and prints the active layout name. It stores a copy of the previous keymap before changing it. Your spaces, terminals, other layouts, global shortcuts, and personal settings stay yours.

## Shortcuts

| Shortcut | In Liquid Glass |
| --- | --- |
| **⌘B** | Toggle the board. Opening from a terminal selects its populated Git project, or **Other**. |
| **⇧⌘B** | Toggle the sidebar. |
| **⌃⌘1–9** | Open or select the project with that number. |
| **⌃⌘0** | Open or select **Other**. The key is zero. |
| **⌥⌘1–9** | Jump to the numbered agent in the displayed project. With the board hidden, jump within the focused terminal’s project and keep the board hidden. |

The board groups linked worktrees and local or remote clones with matching hosted Git remotes. Each card keeps its own branch and changes. Directories outside Git go in **Other**. Each project has its own agent numbers. Additional projects and agents remain clickable. On a new Mac, the board fills as terminals report agent status to Herdr.

## What runs

The board reads terminal and space information from Herdr, reads individual terminal records through `hc get`, and runs read-only Git commands in agent working directories to determine project, branch and diff. For a connected remote space, Herdr runs those Git reads on that machine. Project matching reads the configured remote URL locally. The mod does not fetch from remotes or contact a separate service.

To return to another layout, open the layout picker from the command palette and select it. Installed files are under `~/.config/herdr-app`, or `HERDR_APP_HOME` if set. The layout, board and shortcuts were tested with Herdr Desktop 0.1.18 on macOS. [Layout recipe](RECIPE.md) · [Upstream Herdr license for the adapted stock layout](LICENSES/Herdr-Apache-2.0.txt)
