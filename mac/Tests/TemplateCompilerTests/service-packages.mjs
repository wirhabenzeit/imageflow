// What the Electron app's own code (`rebuildTemplateDependencies` in desktop/dependency-install.ts) makes of the given templates, for the tests of
// mac/Sources/TemplateCompiler to compare with. Nothing here re-states its rules.
//   node service-packages.mjs <npm> <cache> <template>…
// Rebuilds each template in its place with that npm, and prints a line of JSON for each. It needs the repository's node_modules.
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const root = join(dirname(fileURLToPath(import.meta.url)), '../../..');
await mkdir(join(root, '.build'), { recursive: true });
const work = await mkdtemp(join(root, '.build', 'template-packages-'));
try {
  await build({ absWorkingDir: root, entryPoints: ['desktop/dependency-install.ts'], outfile: join(work, 'install.mjs'), bundle: true, platform: 'node', format: 'esm',
    packages: 'external', logLevel: 'error' });
  const { rebuildTemplateDependencies } = await import(pathToFileURL(join(work, 'install.mjs')));
  const [npm, cache, ...templates] = process.argv.slice(2);
  for (const template of templates) {
    console.log(JSON.stringify(await rebuildTemplateDependencies(template, cache, { npm: { command: npm, path: process.env.PATH } }).catch((error) => ({ error: error.message }))));
  }
} finally { await rm(work, { recursive: true, force: true }); }
