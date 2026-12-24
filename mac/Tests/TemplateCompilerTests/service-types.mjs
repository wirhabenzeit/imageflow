// What the type check of the Electron app and its agent tool (desktop/typecheck.ts, with the JavaScript TypeScript) says of the given books, for the tests
// of mac/Sources/TemplateCompiler to compare with. Nothing here re-states its rules.
//   node service-types.mjs <folder for the results> <book>…
// Writes <n>.json for the nth book. It needs the repository's node_modules.
import { cp, mkdir, mkdtemp, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const root = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const runtime = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-types-')));
try {
  // As scripts/stage-desktop.mjs lays the app out.
  await cp(join(root, 'authoring'), join(runtime, 'authoring-types'), { recursive: true });
  await cp(join(root, 'node_modules/@types/react'), join(runtime, 'authoring-types/react-runtime'), { recursive: true });
  await cp(join(root, 'node_modules/csstype'), join(runtime, 'authoring-types/csstype'), { recursive: true });
  await symlink(join(root, 'node_modules'), join(runtime, 'node_modules'));
  await build({ absWorkingDir: root, entryPoints: { 'typecheck-worker': 'desktop/typecheck-worker.ts', typecheck: 'desktop/typecheck.ts' }, outdir: runtime,
    outExtension: { '.js': '.cjs' }, bundle: true, platform: 'node', format: 'cjs', packages: 'external', logLevel: 'error' });
  const { checkTemplateTypes } = (await import(pathToFileURL(join(runtime, 'typecheck.cjs')))).default;
  const [results, ...books] = process.argv.slice(2);
  await mkdir(results, { recursive: true });
  let next = 0;
  // A few at a time, with more than the app's 15 s: these are about the result.
  await Promise.all(Array.from({ length: 4 }, async () => {
    for (let i; (i = next++) < books.length;) {
      await writeFile(join(results, i + '.json'), JSON.stringify(await checkTemplateTypes(books[i], new AbortController().signal, runtime, 120_000)));
    }
  }));
} finally { await rm(runtime, { recursive: true, force: true }); }
