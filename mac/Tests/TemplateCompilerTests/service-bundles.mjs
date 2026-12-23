// What the document service's own code (`bundleTemplate` in desktop/project.ts) makes of the given books, for the tests of
// mac/Sources/TemplateCompiler to compare with. Nothing here re-states its rules.
//   node service-bundles.mjs <folder for the results> <book>…
// Writes <n>/files/… and <n>/answer.json for the nth book. It needs the repository's node_modules (esbuild).
import { mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const root = join(dirname(fileURLToPath(import.meta.url)), '../../..');
await mkdir(join(root, '.build'), { recursive: true });
const work = await mkdtemp(join(root, '.build', 'template-compiler-'));
let service;
try {
  // As mac/service/build.mjs does, which decides what React the service sees.
  await build({ stdin: { resolveDir: root, contents: `
    export { bundleTemplate } from './desktop/project';
    export { templateHash } from './desktop/template-library';` },
    bundle: true, platform: 'node', format: 'esm', target: 'node22', packages: 'external', outfile: join(work, 'service.mjs'), logLevel: 'error',
    banner: { js: "import { createRequire } from 'node:module'; const require = createRequire(import.meta.url); const __dirname = import.meta.dirname;" } });
  service = await import(pathToFileURL(join(work, 'service.mjs')));
} finally { await rm(work, { recursive: true, force: true }); }

const [results, ...books] = process.argv.slice(2);
for (const [i, path] of books.entries()) {
  // As `loadProject` hands it over.
  const book = await realpath(path);
  const folder = join(results, String(i));
  await mkdir(join(folder, 'files'), { recursive: true });
  const hash = await service.templateHash(join(book, 'template')).catch(() => undefined);
  let answer;
  try {
    const started = performance.now();
    const { files, ...rest } = await service.bundleTemplate(book);
    answer = { ...rest, milliseconds: performance.now() - started };
    for (const [name, bytes] of files) await writeFile(join(folder, 'files', name), bytes);
  } catch (error) { answer = { message: error.message, diagnostics: error.diagnostics ?? [] }; }
  await writeFile(join(folder, 'answer.json'), JSON.stringify({ hash, ...answer }));
}
process.exit(0);
