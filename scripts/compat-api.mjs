import { appendFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

// Reports changes to the surfaces that existing books, templates and agents rely on: the book format (project.json,
// photos.json), what sync stores, the template API (runtime exports, contract-1 capabilities, shipped declarations) and the MCP tools'
// argument and result shapes. They are compared with tests/compat/api-snapshot.json.
//
// The surface is frozen at v1.0.0 (#77, docs/releasing.md "1.0 freeze"): a removed or changed entry breaks books,
// templates or agents made for 1.0.0, so CI runs this strictly. Additions extend the surface and are only reported,
// but for one that makes a saved format refuse what it took, such as a required field (tests/compat/README.md).
//
//   node scripts/compat-api.mjs           Report differences as warnings, without failing.
//   node scripts/compat-api.mjs --strict  Fail when an entry of the snapshot was removed or changed, or a saved format
//                                         refuses more; other additions are still only reported. What CI runs.
//   node scripts/compat-api.mjs --write   Accept the current surface as the new snapshot.
//
// `--snapshot=<file>` compares with (or writes) another snapshot file, for this script's own test.
const root = fileURLToPath(new URL('../', import.meta.url));
const snapshotPath = process.argv.find((arg) => arg.startsWith('--snapshot='))?.slice('--snapshot='.length) ?? join(root, 'tests', 'compat', 'api-snapshot.json');
const strict = process.argv.includes('--strict');
const out = join(root, '.build', 'compat');
await mkdir(out, { recursive: true });
await build({
  entryPoints: [join(root, 'tests', 'compat', 'api-surface.ts')], outfile: join(out, 'api-surface.mjs'),
  bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning',
});
const { apiSurface, breakingChanges, compareSurfaces } = await import(pathToFileURL(join(out, 'api-surface.mjs')).href);
const surface = apiSurface(root);

if (process.argv.includes('--write')) {
  await writeFile(snapshotPath, JSON.stringify(surface, null, 2) + '\n');
  console.log('Wrote tests/compat/api-snapshot.json. Commit it with the change it records.');
  process.exit(0);
}

const snapshot = JSON.parse(await readFile(snapshotPath, 'utf8'));
const changes = compareSurfaces(snapshot, surface);
const titles = { bookFormat: 'Book format', syncFormat: 'Sync format', templateApi: 'Template API', mcp: 'MCP tools' };
if (!changes.length) {
  console.log('Compatibility surface matches tests/compat/api-snapshot.json.');
  process.exit(0);
}

const shown = (paths) => paths.slice(0, 40).map((path) => '  ' + path).concat(paths.length > 40 ? ['  … and ' + (paths.length - 40) + ' more'] : []);
const lines = [];
for (const { section, added, narrowed, removed, changed } of changes) {
  lines.push((titles[section] ?? section) + ':');
  if (removed.length) lines.push(' Removed (can break existing books, templates or agents):', ...shown(removed));
  if (changed.length) lines.push(' Changed (can break existing books, templates or agents):', ...shown(changed));
  if (narrowed.length) lines.push(' Added, refusing what was valid (can break existing books or synced records):', ...shown(narrowed));
  if (added.length) lines.push(' Added:', ...shown(added));
}
// Strict, a removed or changed entry fails, and an added one that refuses what was valid; other added ones never do.
const failed = strict && breakingChanges(changes).length > 0;
const advice = failed
  ? 'The surface is checked strictly: an entry that existing books, templates or agents rely on was removed or changed, or a saved format refuses what it took. Restore it, or extend the surface ' +
    'without changing what is there. Only a deliberate, documented break updates the snapshot (`node scripts/compat-api.mjs --write`).'
  : 'If the change is intended, run `node scripts/compat-api.mjs --write` and commit tests/compat/api-snapshot.json. ' +
    (strict ? 'These additions extend the surface and do not fail the check.' : 'Without --strict this is a notice; CI checks strictly and fails on a removed or changed entry, and on an added one that refuses what was valid.');
console.log('The compatibility surface differs from tests/compat/api-snapshot.json.\n\n' + lines.join('\n') + '\n\n' + advice);
if (process.env.GITHUB_ACTIONS) {
  for (const { section, added, narrowed, removed, changed } of changes) {
    const counts = [removed.length && removed.length + ' removed', changed.length && changed.length + ' changed', narrowed.length && narrowed.length + ' added that refuse what was valid', added.length && added.length + ' added'].filter(Boolean);
    console.log('::' + (strict && narrowed.length + removed.length + changed.length ? 'error' : 'warning') + ' title=' + (titles[section] ?? section) + ' changed::' + counts.join(', ') + ' (see the job summary). ' + advice);
  }
  if (process.env.GITHUB_STEP_SUMMARY) {
    await appendFile(process.env.GITHUB_STEP_SUMMARY, '## Compatibility surface changed\n\n```\n' + lines.join('\n') + '\n```\n\n' + advice + '\n');
  }
}
if (failed) process.exitCode = 1;
