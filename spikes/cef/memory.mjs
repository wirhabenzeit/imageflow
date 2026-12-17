import { execFileSync } from 'node:child_process';

// Resident sizes include shared mappings in each process. Do not interpret
// their sum as private memory or the OS's physical footprint.
export function sampleMemory() {
  const rows = execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,rss=,comm='], { encoding: 'utf8' })
    .split('\n').map(line => line.trim().match(/^(\d+)\s+(\d+)\s+(\d+)\s+(.+)$/)).filter(Boolean);
  const groups = new Map([[String(process.ppid), 'AppKit+CEF'], [String(process.pid), 'Node']]);
  for (let changed = true; changed;) {
    changed = false;
    for (const [, pid, parent, , name] of rows) {
      if (!groups.has(parent) || groups.has(pid)) continue;
      groups.set(pid, name.includes('/Electron.app/') ? 'Electron' : groups.get(parent));
      changed = true;
    }
  }
  const totals = {};
  for (const [, pid, , rss] of rows) {
    const group = groups.get(pid);
    if (group) totals[group] = (totals[group] || 0) + Number(rss);
  }
  console.error('Summed RSS (MiB)', Object.fromEntries(Object.entries(totals).map(([k, v]) => [k, Math.round(v / 1024)])));
}
