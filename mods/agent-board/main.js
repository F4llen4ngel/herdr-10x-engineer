import { View, div, svg, image } from "gpui-kit";
import { h_flex, v_flex, ScrollHandle } from "gpui-base";
import { agents, terminals, panes, spaces, machines, focused, theme, layout, props, run, exec, hc, home, window, checking, shared, setShared, nextCommand, closeOverlay, notify } from "herdr";
import { collectAgents, machineOf, shortcutAddress, shortcutToken, shortcutOwnerEnded, workClock, readWorkReport, readCheckout } from "./data.js";

import { OTHER, folderKey, locateProject, identifyProject, updateRegistry, projectPills } from "./projects.js";

const BOARD = "agent-board";
const CLOCKS = "liquid-glass.agent-board.work-times";
const LEGACY = "liquid-glass.agent-board.shortcuts";
const LEGACY_PUBLISHED = "liquid-glass.agent-board.published-shortcuts";
const REGISTRY = "liquid-glass.agent-board.projects.v1";
const BADGES = "liquid-glass.agent-board.project-badges.v1";
const FILTER = "liquid-glass.agent-board.filter.v1";
const CHANGES = "liquid-glass.agent-board.checkout-stats.v1";
const lanes = [
  ["blocked", "Blocked", "No blocked agents"],
  ["working", "Working", "No agents working"],
  ["done", "Done", "No finished agents"]
];
const icon = (name, size, color) => svg("mods/workspace-chrome/" + name + ".svg").size(size).flex_none().text_color(color);
const stopPress = (_event, cx) => cx.stop_propagation();
const toggleBoard = () => run("layout.toggle", {id: BOARD});

function boardNode(node) {
  if (node?.id === BOARD) return node;
  for (const child of node?.children ?? []) {
    const found = boardNode(child);
    if (found) return found;
  }
  return null;
}

function duration(ms) {
  const minutes = Math.max(0, Math.floor(ms / 60000));
  if (minutes < 1) return "<1m";
  if (minutes < 60) return minutes + "m";
  const hours = Math.floor(minutes / 60);
  return hours + "h" + (minutes % 60 ? " " + minutes % 60 + "m" : "");
}

function metadata(glyph, value, detail, t) {
  return h_flex().min_w(0).gap(6).items_center().text_color(t.muted)
    .child(icon(glyph, 13, t.dim)).child(div().min_w(0).truncate().child(value)).tooltip(detail);
}

function keycap(label, t) {
  return h_flex().flex_none().h(17).min_w(17).px(3).items_center().justify_center()
    .rounded(5).border(1).border_color(t.input).bg(t.selected)
    .text_size(10.5).font_semibold().text_color(t.foreground).child(label);
}

function openAgent(address) {
  const live = terminals();
  const row = collectAgents(agents(), live, panes(), spaces()).find(r => r.address === address);
  if (!row || !live.some(t => t.address === address && t.state === "live")) {
    notify({title: "Agent unavailable", body: address, timeout: 2200});
    return;
  }
  if (row.pane) {
    closeOverlay("terminal-peek");
    run("pane.focus", {pane: row.pane});
  } else {
    run("terminal.peek", {terminal: address});
  }
}

function focusPlace(rows) {
  const f = focused();
  const address = f?.shown ?? f?.terminal ?? f?.agent;
  if (!address) return null;
  const row = rows.find(r => r.address === address);
  const cwd = row?.cwd || f?.cwd;
  if (!cwd) return null;
  return {address, cwd, machine: machineOf(address)};
}

function selectGroup(group) {
  const revision = (shared(FILTER)?.revision ?? 0) + 1;
  setShared(FILTER, {group, revision});
  return revision;
}

function knownMember(registry, row) {
  const m = registry?.members[row.address];
  return m?.at === folderKey(row.machine, row.cwd) ? m : null;
}

function notice(title) {
  notify({title, timeout: 2400});
}

export default class AgentBoard extends View {
  init(_props, cx) {
    this.folders = new Map();
    this.repositories = new Map();
    this.scroll = ScrollHandle.new();
    this.checkouts = new Map();
    this.reports = new Map();
    this.slotChecks = new Map();
    this.pending = 0;
    this.timer = null;
    const control = !!props()?.control;
    if (control && !checking()) cx.spawn(async task => {
      // Herdr delivers to both visible copies. Only the toolbar changes focus.
      for (;;) {
        const command = await nextCommand();
        this.command(command, task);
      }
    });
  }

  // At most two reads at once, with a shared result for all agents in the same checkout.
  request(cache, key, ttl, read, cx, now, retain = false) {
    let entry = cache.get(key);
    if (!entry) {
      entry = {value: undefined, error: false, due: 0, busy: false};
      cache.set(key, entry);
    }
    if (this.pending >= 2 || entry.busy || entry.due > now) return entry;
    entry.busy = true;
    this.pending++;
    cx.spawn(async task => {
      try {
        entry.value = await read();
        entry.error = false;
      } catch {
        if (!retain) entry.value = undefined;
        entry.error = true;
      } finally {
        const finished = Date.now();
        entry.due = finished + Math.max(entry.error ? 30000 : ttl, Math.min(120000, 5 * (finished - now)));
        entry.busy = false;
        this.pending--;
        task.notify();
      }
    });
    return entry;
  }

  watchVisibility(shown, focus) {
    if (shown === this.wasShown) return;
    this.wasShown = shown;
    this.projectIntent = null;
    this.jump = null;
    this.opening = shown ? focus : null;
    if (shown) selectGroup(null);
  }

  command(command, cx) {
    const group = /^group-(other|[1-9])$/.exec(command);
    const jump = /^jump-([1-9])$/.exec(command);
    if (!group && !jump) return;
    const node = boardNode(layout());
    if (!node) return;
    const shown = !node.hidden;
    const rows = collectAgents(agents(), terminals(), panes(), spaces());
    const focus = focusPlace(rows);
    this.watchVisibility(shown, focus);
    if (group) {
      this.jump = null;
      const previous = shown ? shared(FILTER)?.group : null;
      if (!shown) {
        this.watchVisibility(true, focus);
        run("layout.show", {id: BOARD});
      }
      const other = group[1] === "other";
      const revision = selectGroup(other ? OTHER : null);
      const index = Number(group[1]) - 1;
      this.projectIntent = other ? null : {index, owner: shared(REGISTRY)?.numbers[index]?.address, revision, previous};
    } else {
      const currentFilter = shared(FILTER), state = shared(REGISTRY);
      const address = focus?.address, membership = state?.members[address];
      const groupAtPress = shown ? currentFilter?.group :
        focus && membership?.at === folderKey(focus.machine, focus.cwd) ? membership.group : null;
      const index = Number(jump[1]) - 1;
      this.jump = {index, shown, group: groupAtPress, owner: state?.slots[groupAtPress]?.[index]?.address, revision: currentFilter?.revision,
        candidates: new Set(rows.map(r => r.address)), source: JSON.stringify(focus), until: Date.now() + 20000};
      const current = this.jump;
      cx.timer.after(20000, task => { if (this.jump === current) task.notify(); });
    }
    cx.notify();
  }

  // Remote configuration is read once per common directory even if several
  // worktrees (or several terminals in one worktree) need it at the same time.
  lookup(place, cx, now, prior) {
    if (!place?.cwd) return {value: null, waiting: false};
    const {machine, cwd} = place, at = folderKey(machine, cwd);
    const f = this.request(this.folders, at, 60000, () => locateProject(cwd, machine, exec), cx, now, true);
    const stale = entry => entry.busy || entry.due <= now;
    const known = prior?.at === at ? prior : null;
    if (f.value === null) return {value: {at, root: null, group: OTHER, name: "Other", detail: ""}, waiting: stale(f)};
    if (!f.value) return {value: f.error ? known : null, waiting: stale(f) || !f.error};
    const {root, common} = f.value;
    const g = this.request(this.repositories, folderKey(machine, common), 60000,
      () => identifyProject(common, root, machine, exec), cx, now, true);
    const fallback = g.error && known?.root === root && known.common === common ? known : null;
    return {value: g.value ? {at, root, common, ...g.value} : fallback, waiting: stale(f) || stale(g) || (!g.value && !g.error)};
  }

  endedMembers(registry, rows, cx, now) {
    const present = new Set(rows.map(r => r.address));
    const unavailable = new Set(machines().filter(m => m.layout !== "ready").map(m => m.name));
    const missing = new Set(), ended = new Set();
    for (const address of Object.keys(registry?.members ?? {})) {
      if (present.has(address) || unavailable.has(machineOf(address))) continue;
      missing.add(address);
      const check = this.request(this.slotChecks, address, 15000, () => shortcutOwnerEnded(address, hc), cx, now);
      if (check.value === true) ended.add(address);
    }
    for (const address of this.slotChecks.keys()) if (!missing.has(address)) this.slotChecks.delete(address);
    return ended;
  }

  control(rows, clocks, t, cx, now, shown) {
    if (checking()) return this.toggle(t, shown, 0);
    const focus = focusPlace(rows);
    this.watchVisibility(shown, focus);
    let state = shared(REGISTRY);
    const knownFolders = new Map(Object.values(state?.members ?? {}).map(m => [m.at, m]));
    const places = new Map(), common = new Set();
    const lookup = place => {
      if (!place?.cwd) return {value: null, waiting: false};
      const key = folderKey(place.machine, place.cwd);
      if (!places.has(key)) {
        places.set(key, this.lookup(place, cx, now, knownFolders.get(key)));
        const folder = this.folders.get(key)?.value;
        if (folder) common.add(folderKey(place.machine, folder.common));
      }
      return places.get(key);
    };
    const source = lookup(this.opening || (this.jump && !shown ? focus : null));
    let waiting = false;
    for (const row of rows) {
      const result = lookup(row);
      row.location = result.value;
      row.waiting = result.waiting;
      if (result.waiting && !result.value) waiting = true;
    }
    for (const key of this.folders.keys()) if (!places.has(key)) this.folders.delete(key);
    for (const key of this.repositories.keys()) if (!common.has(key)) this.repositories.delete(key);

    const ended = this.endedMembers(state, rows, cx, now);
    if (state || !waiting) {
      const next = updateRegistry(state, rows, ended, shared(LEGACY) ?? [], shared(LEGACY_PUBLISHED) ?? []);
      if (next !== state && (state || rows.some(r => r.location))) setShared(REGISTRY, next);
      state = next;
    }
    this.observeClocks(rows, clocks, cx, now);
    const badges = shared(BADGES) ?? {};
    const groups = new Set(Object.values(state?.members ?? {}).map(m => m.group));
    const filter = shared(FILTER) ?? {group: null, revision: 0};
    let selected = filter.group;
    if (this.projectIntent?.revision !== filter.revision) this.projectIntent = null;
    if (shown && this.projectIntent && state) {
      const {index, owner, previous} = this.projectIntent;
      const slot = state.numbers[index];
      const id = owner && owner !== slot?.address ? null : shortcutAddress(state.numbers, badges.groups ?? [], index);
      if (id || slot || !waiting) {
        this.projectIntent = null;
        selected = id || (groups.has(previous) ? previous : null);
        if (!id) {
          this.jump = null;
          notice(slot ? "Check the new project number on the board" : "No project assigned to ⌃⌘" + (index + 1));
        }
      }
    }
    if (shown && !this.projectIntent) {
      if (selected && selected !== OTHER && state && !groups.has(selected) && !waiting) {
        selected = null;
        this.opening = focus;
      }
      if (!selected) {
        const opening = this.opening ? lookup(this.opening) : source;
        if (!opening.waiting && (opening.value?.group === OTHER || !waiting || groups.has(opening.value?.group))) {
          selected = groups.has(opening.value?.group) ? opening.value.group : OTHER;
        }
      }
      if (selected) this.opening = null;
    }
    if (shown && selected !== filter.group) setShared(FILTER, {group: selected, revision: filter.revision});
    if (shown && window()?.visible) {
      this.refreshGit(rows.filter(r => r.location && r.location.group === selected), cx, now);
      this.startClock(cx);
    }
    if (this.jump) this.finishJump(rows, focus, shown, selected, filter.revision, source, state, badges, waiting, now);

    const row = rows.find(r => r.address === focus?.address);
    const own = row && knownMember(state, row)?.group;
    const scope = shown ? selected : own;
    const slots = state?.slots[scope] ?? [];
    const index = own && own === scope ? slots.findIndex(s => s?.address === row.address) : -1;
    const number = shortcutAddress(slots, badges.agents?.[scope] ?? [], index) ? index + 1 : 0;
    return this.toggle(t, shown, number);
  }

  finishJump(rows, focus, shown, selected, revision, source, state, badges, waiting, now) {
    const job = this.jump;
    if (job.shown !== shown || (shown ? job.revision !== revision : job.source !== JSON.stringify(focus))) {
      this.jump = null;
      return;
    }
    const scope = shown ? selected : source.value?.group;
    const slots = state?.slots[scope] ?? [];
    const slot = slots[job.index];
    if ((job.group && scope && job.group !== scope) || (scope && state && job.owner && slot?.address !== job.owner)) {
      this.jump = null;
      return;
    }
    if (slot && job.candidates && !job.candidates.has(slot.address)) {
      this.jump = null;
      return notice("This agent arrived after the shortcut was pressed");
    }
    if (scope) job.group = scope;
    if (slot) job.owner = slot.address;
    const target = rows.find(r => r.address === slot?.address);
    const unresolved = !state || (shown ? !selected : source.waiting) || target?.waiting || (!slot && waiting);
    if (unresolved && now < job.until) return;
    this.jump = null;
    if (!scope || unresolved) return notice("Couldn’t determine the project for this jump");
    const addr = shortcutAddress(slots, badges.agents?.[scope] ?? [], job.index);
    if (!addr) return notice(slot ? "Open this project on the board to see the new agent number" :
      "No agent assigned to ⌥⌘" + (job.index + 1) + " in this group");
    if (target?.location?.group !== scope) return notice("Agent unavailable in this project");
    openAgent(addr);
  }

  observeClocks(rows, clocks, cx, now) {
    const next = {}, wanted = new Set();
    let changed = false;
    for (const row of rows) {
      const old = clocks[row.address];
      let details = row;
      if (!row.since) {
        const key = JSON.stringify([row.address, row.status, row.seq, row.turn]);
        wanted.add(key);
        const report = this.request(this.reports, key, Infinity, () => readWorkReport(row.address, row.status, hc), cx, now);
        if (!report.value && !report.error && old) {
          next[row.address] = old;
          continue;
        }
        details = {...row, born: old?.born ?? row.born, turn: old?.turn ?? row.turn, ...report.value};
      }
      next[row.address] = workClock(details, old, now);
      if (next[row.address] !== old) changed = true;
    }
    for (const key of this.reports.keys()) if (!wanted.has(key)) this.reports.delete(key);
    if (rows.length && (changed || Object.keys(clocks).length !== rows.length)) setShared(CLOCKS, next);
  }

  refreshGit(rows, cx, now) {
    const wanted = new Set(), snapshot = {};
    for (const row of rows) {
      const root = row.location?.root;
      if (!root) continue;
      const key = folderKey(row.machine, root);
      if (wanted.has(key)) continue;
      wanted.add(key);
      const entry = this.request(this.checkouts, key, 20000, () => readCheckout(root, row.machine, exec), cx, now);
      if (entry.value || entry.error) snapshot[key] = {value: entry.value ?? null, error: entry.error};
    }
    for (const key of this.checkouts.keys()) if (!wanted.has(key)) this.checkouts.delete(key);
    const signature = JSON.stringify(snapshot);
    if (signature !== this.lastChanges) {
      this.lastChanges = signature;
      setShared(CHANGES, snapshot);
    }
  }

  // Status changes redraw natively. This timer only advances minute labels and refreshes Git.
  startClock(cx) {
    if (this.timer) return;
    this.timer = cx.timer.every(15000, task => {
      if (!window()?.visible || boardNode(layout())?.hidden) {
        this.timer.cancel();
        this.timer = null;
      } else task.notify();
    });
  }

  toggle(t, shown, number) {
    return h_flex().size_full().items_center().justify_center()
      .child(h_flex().id("agent-board-toggle").h(30).px(11).gap(6).items_center().rounded_full()
        .border(1).border_color(shown ? t.input : t.border).bg(shown ? t.selected : t.chrome)
        .text_size(12.5).font_semibold().text_color(shown ? t.foreground : t.muted)
        .hover(el => el.bg(t.hover).text_color(t.foreground)).cursor_pointer()
        .on_mouse_down("left", stopPress).on_click(toggleBoard)
        .tooltip((shown ? "Hide" : "Show") + " agent board (⌘B)" + (number ? " · Current agent ⌥⌘" + number : ""))
        .child(number ? keycap(String(number), t) : icon("layers", 15, shown ? t.accent : t.muted)).child("Board"));
  }

  gitRow(row, t) {
    const root = row.location?.root;
    const entry = row.changes;
    const stats = entry?.value;
    const branch = stats?.branch || row.branch;
    if (!root && !branch) {
      const label = root === null ? "Outside Git" : row.cwd ? "Checking Git…" : "Git unavailable";
      return metadata("git-branch", label, label, t);
    }
    const tree = root?.replace(/[\\/]+$/, "").split(/[\\/]/).pop() || root;
    return h_flex().w_full().min_w(0).gap(10).items_center()
      .when(!!branch, el => el.child(metadata("git-branch", branch, "Branch · " + branch, t)))
      .when(!!tree, el => el.child(metadata("layers", tree, "Worktree · " + root, t)))
      .when(!stats && !branch, el => el.child(div().text_color(t.dim).child(entry?.error ? "Git unavailable" : "Checking Git…")));
  }

  card(row, clock, now, t, localHome, localName) {
    const program = row.program;
    const where = (row.machine || localName) + " · " + row.space;
    let cwd = row.cwd;
    if (!row.machine && localHome && (cwd === localHome || cwd?.startsWith(localHome + "/"))) cwd = "~" + cwd.slice(localHome.length);
    const root = row.location?.root;
    const repo = row.changes;
    const stats = repo?.value;
    const ms = clock?.start != null ? now - clock.start : clock?.ms;
    const elapsed = ms != null ? (clock.estimated ? "~" : "") + duration(ms) + " work" : "";
    const tile = div().size(18).flex_none().rounded(5).flex().items_center().justify_center()
      .bg(program?.tile || t.raised).child(program?.icon
        ? (program.tint ? svg(program.icon).size(13).text_color(program.color || t.foreground) : image(program.icon).size(13))
        : icon("terminal", 12, t.foreground));

    return v_flex().id("agent-card-" + row.address).w_full().flex_none().min_w(0).gap(5).px(10).py(8)
      .rounded(12).border(1).border_color(row.focused ? t.input : t.border).bg(t.surface)
      .hover(el => el.border_color(t.accent)).cursor_pointer().on_click(() => openAgent(row.address))
      .child(h_flex().w_full().min_w(0).items_center().gap(7)
        .child(div().min_w(0).truncate().text_size(14).font_bold().text_color(t.foreground)
          .child(row.task).tooltip(row.task + " · " + row.address))
        .when(!!row.shortcut, el => el.child(keycap("⌥⌘" + row.shortcut, t)))
        .child(div().flex_1().min_w(0))
        .when(row.status === "idle", el => el.child(div().flex_none().text_size(10.5).text_color(t.dim).child("Idle")))
        .when(!!elapsed, el => el.child(h_flex().flex_none().gap(4).items_center().text_size(11).text_color(t.muted)
          .tooltip(clock.start != null ? "Time in this working interval" : "Length of the last observed working interval")
          .child(icon("clock", 12, t.dim)).child(elapsed))))
      .child(h_flex().w_full().min_w(0).items_center().gap(6).child(tile)
        .child(div().min_w(0).truncate().text_size(12).text_color(t.muted).child(row.name)))
      .child(metadata(row.machine ? "server" : "monitor", where, "Machine and space · " + where, t))
      .child(metadata("folder", cwd || "Folder unavailable", row.cwd || "No working directory reported", t))
      .child(this.gitRow(row, t))
      .when(!!stats, el => el.child(h_flex().gap(8).items_center().text_size(11.5).font_semibold()
        .tooltip("Tracked lines against the last commit. New files are counted separately.")
        .child(div().text_color(stats.added ? t.done : t.dim).child("+" + stats.added))
        .child(div().text_color(stats.removed ? t.blocked : t.dim).child("−" + stats.removed))
        .when(stats.untracked > 0, e => e.child(div().text_color(t.muted).child(stats.untracked + " new")))
        .when(stats.binary > 0, e => e.child(div().text_color(t.muted).child(stats.binary + " binary")))))
      .when(!!root && !!repo?.error, el => el.child(div().text_color(t.dim).child("Changes unavailable")));
  }

  lane([key, name, empty], rows, clocks, now, t, localHome, localName) {
    return v_flex().flex_1().min_w(200).h_full().min_h(0).gap(5).p(7)
      .rounded(14).border(1).border_color(t.border).bg(t.chrome)
      .child(h_flex().h(23).px(3).flex_none().items_center().gap(7)
        .child(div().size(7).flex_none().rounded_full().bg(t[key]))
        .child(div().flex_1().font_semibold().text_size(13).text_color(t.foreground).child(name))
        .child(div().px(7).rounded_full().bg(t.hover).text_size(11.5).text_color(t.muted).child(String(rows.length))))
      .child(v_flex().id("board-scroll-" + key).flex_1().min_h(0).w_full().gap(6).overflow_y_scrollbar()
        .when(!rows.length, el => el.child(div().px(4).py(7).text_color(t.dim).child(empty)))
        .children(rows.map(row => this.card(row, clocks[row.address], now, t, localHome, localName))));
  }

  selector(pills, selected, t) {
    const index = pills.findIndex(p => p.id === selected);
    const order = JSON.stringify(pills.map(p => [p.id, p.label]));
    if (this.lastPill !== selected || this.pillOrder !== order) {
      this.lastPill = selected;
      this.pillOrder = order;
      if (index >= 0) this.scroll.scroll_to_item(index);
    }
    return h_flex().id("board-projects").flex_1().min_w(0).h_full().items_center().gap(4)
      .overflow_x_scroll().track_scroll(this.scroll)
      .on_size_change((_size, cx) => { if (index >= 0) { this.scroll.scroll_to_item(index); cx.notify(); } })
      .children(pills.map(p => {
        const active = selected === p.id;
        const key = p.id === OTHER ? "⌃⌘0" : p.number ? "⌃⌘" + p.number : "";
        return h_flex().id("board-project-" + p.id).flex_none().h(24).px(8).gap(5).items_center().rounded_full()
          .border(1).border_color(active ? t.input : t.border).bg(active ? t.selected : t.chrome)
          .text_color(active ? t.foreground : t.muted).text_size(12).font_semibold()
          .hover(el => el.bg(active ? t.selected : t.hover)).cursor_pointer()
          .on_mouse_down("left", stopPress).on_click(() => selectGroup(p.id))
          .tooltip(p.detail + (key ? " · " + key : ""))
          .child(div().max_w(165).truncate().child(p.label)).when(!!key, el => el.child(keycap(key, t)));
      }));
  }

  render(cx) {
    const t = theme(), now = Date.now(), node = boardNode(layout());
    const rows = collectAgents(agents(), terminals(), panes(), spaces());
    const clocks = shared(CLOCKS) ?? {};
    const shown = !!node && !node.hidden;
    if (props()?.control) return this.control(rows, clocks, t, cx, now, shown);

    const showing = !checking() && window()?.visible && shown;
    const state = shared(REGISTRY);
    const badges = shared(BADGES) ?? {};
    const selected = checking() ? OTHER : shared(FILTER)?.group;
    const pills = projectPills(state);
    const slots = state?.slots[selected] ?? [];
    const visible = [], changes = shared(CHANGES) ?? {};
    for (const row of rows) {
      row.location = knownMember(state, row);
      if (!row.location || row.location.group !== selected) continue;
      row.changes = row.location.root ? changes[folderKey(row.machine, row.location.root)] : null;
      row.shortcut = slots.findIndex(slot => slot?.address === row.address) + 1;
      visible.push(row);
    }
    if (showing) this.startClock(cx);
    const localName = window()?.platform === "macos" ? "This Mac" : "This computer";
    const localHome = home();
    const board = v_flex().id("board-content").size_full().min_w(0).min_h(0).px(12).py(9).gap(7).text_size(11.8)
      .child(h_flex().w_full().min_w(0).h(27).flex_none().items_center().gap(8)
        .child(icon("layers", 17, t.accent))
        .child(div().flex_none().font_semibold().text_size(16).text_color(t.foreground).child("Agent board"))
        .child(this.selector(pills, selected, t))
        .child(div().id("board-hide").size(23).flex_none().rounded_full().flex().items_center().justify_center()
          .hover(el => el.bg(t.hover)).cursor_pointer().on_click(toggleBoard).tooltip("Hide agent board")
          .child(icon("x", 14, t.muted))))
      .child(selected ? h_flex().id("board-lanes").flex_1().min_h(0).w_full().gap(8).overflow_x_scrollbar()
        .children(lanes.map(lane => this.lane(lane, visible.filter(r => r.lane === lane[0]), clocks, now, t, localHome, localName)))
        : div().p(8).text_color(t.muted).child("Finding project…"));
    if (showing) {
      const groups = (badges.groups ?? []).slice();
      const agents = (badges.agents?.[selected] ?? []).slice();
      let changed = false;
      for (const p of pills) {
        const i = p.number - 1;
        const slot = state?.numbers[i];
        if (slot?.recycled && groups[i] !== shortcutToken(slot)) { groups[i] = shortcutToken(slot); changed = true; }
      }
      for (const row of visible) {
        const i = row.shortcut - 1;
        const slot = slots[i];
        if (slot?.recycled && agents[i] !== shortcutToken(slot)) { agents[i] = shortcutToken(slot); changed = true; }
      }
      if (changed) setShared(BADGES, {groups, agents: selected ? {...badges.agents, [selected]: agents} : badges.agents ?? {}});
    }
    return board;
  }
}
