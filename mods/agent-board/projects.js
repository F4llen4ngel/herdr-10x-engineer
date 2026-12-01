import { assignShortcuts, locateCheckout } from "./data.js";

export const OTHER = "other";
export const folderKey = (machine, cwd) => JSON.stringify([machine, cwd]);
const endLine = value => value.replace(/\r?\n$/, "");
const leaf = path => path.replace(/[\\/]+$/, "").split(/[\\/]/).pop();

// Git returns one path per call. A newline can be part of either path.
export async function locateProject(cwd, machine, exec) {
  const root = await locateCheckout(cwd, machine, exec);
  if (root === null) return null;
  const r = await exec("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], {cwd, on: machine, timeout: 8000});
  if (r.code !== 0 || !endLine(r.stdout)) throw new Error("Repository directory unavailable");
  return {root, common: endLine(r.stdout)};
}

export function hostedRemote(value) {
  const url = value.trim().split(/[?#]/, 1)[0];
  const uri = /^(https?|ssh|git):\/\/(?:[^/@]*@)?(\[[\da-f:]+\]|[\w.-]+)(?::(\d+))?\/(.+)$/i.exec(url);
  const scp = !uri && !url.includes("://") && !/^[\w+-]+::/.test(url) && !/^[a-z]:[\\/]/i.test(url) && /^(?:[^/@:\s]+@)?(\[[\da-f:]+\]|[\w.-]+):([^\\].*)$/i.exec(url);
  if (!uri && !scp) return null;
  const host = (uri ? uri[2] : scp[1]).toLowerCase();
  const standard = {https: "443", http: "80", ssh: "22", git: "9418"};
  const port = uri?.[3];
  const authority = host + (port && port !== standard[uri[1].toLowerCase()] ? ":" + port : "");
  let path = (uri ? uri[4] : scp[2]).replace(/^\/+|\/+$/g, "").replace(/\.git$/i, "");
  if (!path || /[\u0000-\u001f]/.test(path)) return null;
  if (host === "github.com") path = path.toLowerCase();
  const detail = authority + "/" + path;
  return {group: "remote:" + detail, name: path.split("/").pop(), detail};
}

export async function identifyProject(common, root, machine, exec) {
  const opts = {cwd: root, on: machine, timeout: 8000};
  const list = await exec("git", ["remote"], opts);
  if (list.code !== 0) throw new Error("Cannot read Git remotes");
  const names = endLine(list.stdout).split(/\r?\n/).filter(Boolean);
  const remote = names.includes("origin") ? "origin" : names.length === 1 ? names[0] : null;
  if (remote) {
    const r = await exec("git", ["remote", "get-url", "--", remote], opts);
    if (r.code !== 0) throw new Error("Cannot read Git remote");
    const hosted = hostedRemote(endLine(r.stdout));
    if (hosted) return hosted;
  }
  const main = common.replace(/[\\/](?:\.git|\.bare)$/, "");
  return {group: "local:" + folderKey(machine, common), name: leaf(main).replace(/\.git$/, "") || leaf(root),
    detail: (machine || "This Mac") + " · " + main};
}

// A missing row can be an offline machine. Only a confirmed exit or a new
// location releases its old number. Keep the empty slots as reuse markers.
export function updateRegistry(previous, rows, ended, legacy = [], legacyPublished = []) {
  const members = {...previous?.members}, slots = {...previous?.slots};
  let changed = !previous;
  for (const address of ended) {
    if (members[address]) { delete members[address]; changed = true; }
  }
  const ordered = rows.slice();
  const legacyOrder = new Map(legacy.map((slot, i) => [slot?.address, i]));
  if (legacy.length) ordered.sort((a, b) => (legacyOrder.get(a.address) ?? 99) - (legacyOrder.get(b.address) ?? 99));
  for (const {address, location} of ordered) {
    if (!location) continue;
    const old = members[address];
    if (old?.at === location.at && old.group === location.group && old.root === location.root && old.common === location.common &&
        old.name === location.name && old.detail === location.detail) continue;
    members[address] = location;
    changed = true;
  }
  if (!changed) return previous;

  const generation = (previous?.generation ?? 0) + 1;
  const markReuse = (next, prior) => next === prior ? prior : next.map((s, i) =>
    s?.recycled && s !== prior[i] ? {...s, generation} : s);
  const groups = new Map();
  for (const [address, m] of Object.entries(members)) {
    if (!groups.has(m.group)) groups.set(m.group, []);
    groups.get(m.group).push({address});
  }
  // Members restored from shared storage may be in address order. Live rows
  // supply the initial agent/legacy order; the allocator preserves existing slots.
  for (const group of new Set([...Object.keys(slots), ...groups.keys()])) {
    const entries = groups.get(group) ?? [];
    const live = new Set(entries.map(r => r.address));
    const prior = slots[group] ?? [];
    const retired = new Set(prior.filter(s => s && !live.has(s.address)).map(s => s.address));
    const next = assignShortcuts(prior, entries, retired);
    const migrated = next !== prior && legacy.length ? next.map((s, i) => {
      if (!s || prior[i] === s || i >= legacy.length) return s;
      if (previous && (previous.members[s.address] || !legacyOrder.has(s.address))) return s;
      const old = legacy[i];
      return !old || old.address !== s.address || (old.recycled && legacyPublished[i] !== s.address)
        ? {...s, recycled: true} : s;
    }) : next;
    slots[group] = markReuse(migrated, prior);
  }
  const numbered = [...groups.keys()].filter(id => id !== OTHER).map(address => ({address}));
  const oldNumbers = previous?.numbers ?? [];
  const gone = new Set(oldNumbers.filter(s => s && !groups.has(s.address)).map(s => s.address));
  return {members, slots, generation, numbers: markReuse(assignShortcuts(oldNumbers, numbered, gone), oldNumbers)};
}

export function projectPills(registry) {
  const groups = new Map();
  for (const m of Object.values(registry?.members ?? {})) {
    if (m.group !== OTHER) groups.set(m.group, m);
  }
  const names = new Set(["Other"]), duplicates = new Set();
  for (const m of groups.values()) {
    if (names.has(m.name)) duplicates.add(m.name);
    names.add(m.name);
  }
  const result = Array.from(groups.values(), m => ({
    id: m.group, label: duplicates.has(m.name) ? m.detail : m.name, detail: m.detail,
    number: registry.numbers.findIndex(s => s?.address === m.group) + 1
  }));
  result.sort((a,b) => (a.number || 10) - (b.number || 10) || a.label.localeCompare(b.label));
  result.push({id: OTHER, label: "Other", detail: "Agents outside a Git project", number: 0});
  return result;
}
