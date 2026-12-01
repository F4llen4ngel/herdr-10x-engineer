const states = new Set(["blocked", "working", "done", "idle"]);

export function machineOf(address) {
  const slash = address.indexOf("/");
  return slash < 0 ? null : address.slice(0, slash);
}

export function collectAgents(agents, terminals, panes, spaces) {
  const listed = new Map(agents.map(a => [a.address, a]));
  const core = new Map(terminals.map(t => [t.address, t]));
  const paneByTerminal = new Map(panes.map(p => [p.terminal, p]));
  const spaceById = new Map(spaces.map(s => [s.id, s]));

  function owningSpace(address) {
    const visited = new Set();
    while (address && !visited.has(address)) {
      visited.add(address);
      const t = core.get(address);
      const label = t?.labels?.["herdr.space"];
      const host = machineOf(address);
      const id = listed.get(address)?.space ?? (host && label ? host + "/" + label : label);
      if (spaceById.has(id)) return spaceById.get(id);
      address = t?.parent;
    }
    return null;
  }

  const addresses = new Set(listed.keys());
  for (const t of terminals) {
    if (t.state === "live" && (t.program?.agent || t.reported || t.report?.app)) addresses.add(t.address);
  }
  const cards = [];
  for (const address of addresses) {
    const agent = listed.get(address), term = core.get(address), pane = paneByTerminal.get(address);
    const word = agent?.status ?? term?.status;
    const status = word === "error" ? "blocked" : word;
    if (!states.has(status)) continue;
    const space = owningSpace(address);
    const program = agent?.program ?? term?.program;
    const name = program?.name || agent?.app || term?.report?.app || "Agent";
    const title = (agent?.pane_name || agent?.title || term?.title || "").replace(/^[^\p{L}\p{N}\p{Ps}\p{Pi}~/]+/u, "").trim();
    const tab = space?.tabs?.find(t => t.id === agent?.tab && t.named);
    const task = tab?.name || (title !== name && title !== address ? title : "") || term?.name || address;
    cards.push({
      address, name, task, program, status, lane: status === "idle" ? "done" : status,
      pane: pane?.pane ?? agent?.pane ?? null, focused: !!agent?.focused,
      space: space?.name || agent?.space_name || "No space",
      machine: machineOf(address) ?? (agent ? space?.machine ?? null : null),
      cwd: pane?.cwd || term?.foreground?.cwd || term?.cwd || null,
      branch: pane?.branch || null,
      born: term?.created_ms ?? null, turn: term?.turn ?? null, since: term?.status_ms ?? null,
      seq: agent?.seq ?? term?.seq ?? null
    });
  }
  return cards;
}

// A null slot was used before. Its next owner must be shown on the board first.
export function assignShortcuts(previous, rows, retired) {
  const live = new Set(rows.map(row => row.address));
  const slots = previous.map(slot =>
    slot && retired.has(slot.address) && !live.has(slot.address) ? null : slot);
  const assigned = new Set(slots.map(slot => slot?.address));
  for (const address of live) {
    if (assigned.has(address)) continue;
    const free = slots.indexOf(null);
    if (free >= 0) slots[free] = {address, recycled: true};
    else if (slots.length < 9) slots.push({address, recycled: false});
    else break;
    assigned.add(address);
  }
  return slots.length === previous.length && slots.every((s, i) => s === previous[i]) ? previous : slots;
}

export function shortcutToken(slot) {
  return slot?.generation == null ? slot?.address : JSON.stringify([slot.address, slot.generation]);
}

export function shortcutAddress(slots, published, index) {
  const slot = slots[index];
  if (!slot || (slot.recycled && published[index] !== shortcutToken(slot))) return null;
  return slot.address;
}

// A remote disconnect can also remove a card. Release its number only on a terminal-specific answer.
export async function shortcutOwnerEnded(address, hc) {
  const result = await hc(["get", address, "--json"]);
  const reply = JSON.parse((result.stdout || result.stderr).trim());
  if (result.code !== 0) return reply.error?.kind === "not_found" && /^no terminal\b/i.test(reply.error.message);
  if (reply.state === "finished") return true;
  // An agent started in a shell can exit while the tab and its original shell stay alive.
  const foreground = reply.foreground;
  return reply.state === "live" && reply.status === null && Number.isInteger(reply.pid) &&
    foreground?.pid === reply.pid && /^(?:sh|bash|dash|zsh|ksh|mksh|fish|csh|tcsh|nu|pwsh|powershell|cmd)(?:\.exe)?$/i.test(foreground.name);
}

// Some app versions omit the per-terminal timestamps from terminals() even though core reports them.
export async function readWorkReport(address, expected, hc) {
  const result = await hc(["get", address, "--json"]);
  if (result.code !== 0) throw new Error("Terminal report unavailable");
  const record = JSON.parse(result.stdout);
  const word = record.status?.state ?? record.status;
  const normalize = s => s === "error" ? "blocked" : s === "done" ? "idle" : s;
  if (normalize(word) !== normalize(expected)) throw new Error("Terminal changed state");
  return {born: record.created_ms ?? null, since: record.status_ms ?? null, turn: record.turn ?? null};
}

// The core increments turn on leaving working. A skipped turn has no recoverable duration.
export function workClock(row, previous, now) {
  const old = previous?.born === row.born ? previous : null;
  const reportedAt = Number.isFinite(row.since) && row.since > 0 ? row.since : null;
  const stamp = reportedAt == null ? null : Math.min(reportedAt, now);
  if (row.status === "working") {
    if (old?.start != null && old.turn === row.turn && (!reportedAt || old.reportedAt === reportedAt)) return old;
    return {born: row.born, turn: row.turn, start: stamp ?? now, reportedAt, ms: null, estimated: !stamp || reportedAt > now};
  }
  if (old && old.start == null && old.turn === row.turn) return old;
  const consecutive = old && (row.turn == null || old.turn == null || row.turn === old.turn + 1 || row.turn === old.turn);
  const known = consecutive && old.start != null && (!stamp || stamp >= old.start);
  return {born: row.born, turn: row.turn, start: null, ms: known ? (stamp ?? now) - old.start : null,
    estimated: !!(known && (old.estimated || !stamp))};
}

const readFlags = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "diff.autoRefreshIndex=false"];

export async function locateCheckout(cwd, machine, exec) {
  const result = await exec("git", [...readFlags, "rev-parse", "--show-toplevel"], {cwd, on: machine, timeout: 8000});
  if (result.code === 0) return result.stdout.replace(/\r?\n$/, "");
  if (/not a git repository|must be run in a work tree/i.test(result.stderr)) return null;
  throw new Error(result.stderr || "Git is unavailable");
}

export async function readCheckout(root, machine, exec) {
  async function git(args) {
    const r = await exec("git", [...readFlags, ...args], {cwd: root, on: machine, timeout: 12000});
    if (r.code !== 0) throw new Error(r.stderr || "Git is unavailable");
    return r.stdout;
  }
  const records = (await git(["status", "--porcelain=v2", "--branch", "--no-ahead-behind",
    "--untracked-files=all", "--no-renames", "-z"])).split("\0");
  let branch = "", oid = "", untracked = 0, tracked = false;
  for (const record of records) {
    if (record.startsWith("# branch.head ")) branch = record.slice(14);
    else if (record.startsWith("# branch.oid ")) oid = record.slice(13);
    else if (record.startsWith("? ")) untracked++;
    else if (/^[12u] /.test(record)) tracked = true;
  }
  if (branch === "(detached)") branch = "Detached " + oid.slice(0, 8);
  const counts = {branch, added: 0, removed: 0, binary: 0, untracked};
  if (!tracked) return counts;
  // Empty input gives the empty tree ID for both SHA-1 and SHA-256 repositories without writing an object.
  const base = oid === "(initial)" ? (await git(["hash-object", "-t", "tree", "--stdin"])).trim() : oid;
  const stats = (await git(["diff", "--no-ext-diff", "--no-textconv", "--find-renames", "--numstat", "-z", base, "--"])).split("\0");
  for (let i = 0; i < stats.length; i++) {
    const entry = /^(\d+|-)\t(\d+|-)\t/.exec(stats[i]);
    if (!entry) continue;
    if (entry[1] === "-") counts.binary++;
    else { counts.added += Number(entry[1]); counts.removed += Number(entry[2]); }
    if (stats[i].length === entry[0].length) i += 2; // NUL-delimited old and new names for a rename.
  }
  return counts;
}
