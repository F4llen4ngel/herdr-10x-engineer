# Liquid Glass

A dark, frosted macOS workspace for moving between agents in the projects you work on. The board sits above the terminal, so the selected agent stays in view while you check progress.

![Liquid Glass workspace with synthetic agent activity](preview.png)

## What you see

The left sidebar contains the space list and agent list. The 50-pixel toolbar holds tabs and a Board button. Below it, a glass panel contains a row of project pills and three columns, **Blocked**, **Working** and **Done**. A card leads with the tab or task title, then shows the agent, machine and space, working directory, branch or worktree, and available changes and work time. The active terminal sits below the board. A collapsible files and changes pane sits on the right, and a narrow status bar spans the bottom.

The layout uses the system UI font, a blue-to-violet gradient, macOS window blur, translucent borders and 20-pixel rounded terminal panes. Its transparent terminal background and solid pane fill keep the corners clean.

## How it behaves

Use **⌘B** for the board and **⇧⌘B** for the sidebar. Opening the board follows the focused terminal’s project. Clicking a project or pressing **⌃⌘1–9** selects it. **⌃⌘0** selects Other. Click a card or press its **⌥⌘1–9** to focus the exact pane, or peek a helper with no pane. A hidden-board jump uses the focused terminal’s project. The board retains its visibility during agent jumps.

Agent-reported working, blocked and done states determine the lanes. Error appears in Blocked. Idle appears in Done with an Idle label. Hovering over metadata reveals details, including the full working directory. Worktree changes belong to that checkout. Projects and agents above the nine numbered slots remain clickable.

## Built from

`layouts/liquid-glass.json` adapts Herdr’s stock main layout. The workspace uses the shipped `workspace-chrome`, `spaces`, `agents`, `tabs`, `pane`, `files`, `changes` and `workspace-status` mods and the stock icon set. The layout picker uses `layouts/liquid-glass.svg`.

The custom `agent-board` mod has two instances. The one in the toolbar takes `control: true`, handles shortcuts and resolves project identities. The panel renders cards, project pills and counts. It reads Herdr’s agent, terminal, pane, space and machine models, persists slot assignments in Herdr shared state, runs `hc get` and queries Git with `rev-parse`, `remote`, `status` and `diff`. Its actions include `layout.show`, `layout.toggle`, `pane.focus` and `terminal.peek`.

## Watch out

Git must be available on a terminal’s host for project and diff metadata. An agent must report status to Herdr to appear. A silent shell can supply the current project for a shortcut without becoming a card. Distinct hosted repos with the same short name get qualified labels. Local-only repositories keep machine-specific identities. The installer scopes its shortcut overrides to this layout; a user’s more-specific terminal bindings can take precedence.

## Done when

- A single downloaded `install.sh`, a ZIP, and an agent following the repository URL can each activate the layout on a Mac.
- **⌘B** hides and shows the panel above the terminal. **⌃⌘0** opens Other.
- Two agents in worktrees of one project share a pill and show their respective checkout details.
- Switching projects changes all three column counts. **⌥⌘1** targets the displayed project while the board is open and the focused terminal’s project while hidden.
- A repeat installation reuses the layout, and pre-existing custom layouts and shortcuts are preserved.
