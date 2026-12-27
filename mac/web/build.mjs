// Bundles, for plain Node, ../service/session.ts and the backend.ts it serves from (which imports desktop/*.ts) into
// backend.generated.mjs, for the editor page, page-host.ts into page-host.generated.js, and for the app's JavaScriptCore,
// agent-checks.ts into agent-checks.generated.js (all git-ignored). `build.mjs agent-checks FILE` writes only the last one, there.
// mac/build.sh runs this; worker.mjs does so only when what the bundles were made of has changed since
// (`isBuilt`), as a short-lived child process, so esbuild is neither loaded nor left running in the worker.
import { readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { relative, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
export const backendBundle = file('../service/backend.generated.mjs');
export const pageHostBundle = file('./page-host.generated.js');
const agentChecksBundle = file('./agent-checks.generated.js');
const record = file('./build.generated.json');
// What a bundle depends on besides the sources esbuild names.
const settings = ['mac/web/build.mjs', 'tsconfig.json', 'mac/web/tsconfig.json', 'package-lock.json'];

/** A file as it was last written; empty for one that is not there. */
async function mark(path) {
  try { const { size, mtimeMs } = await stat(path); return size + ' ' + mtimeMs; } catch { return ''; }
}

/** Whether the bundles are there and made of the sources as they are now. */
export async function isBuilt() {
  try {
    const marks = Object.entries(JSON.parse(await readFile(record, 'utf8')));
    return marks.length > 0 && (await Promise.all(marks.map(async ([path, known]) => known !== '' && await mark(resolve(root, path)) === known))).every(Boolean);
  } catch { return false; }
}

// Only when something is built.
const esbuild = async () => (await import('esbuild')).build;
const common = { bundle: true, write: false, metafile: true, logLevel: 'warning', absWorkingDir: root };

/**
 * agent-checks.ts takes pure functions from modules of the Electron app that also import Node, sharp and React. No module does anything when it is imported,
 * so what is not used is left out with all it needs. The bundle must be free of packages: JavaScriptCore has none.
 */
async function bundleAgentChecks(bundle) {
  const result = await bundle({
    ...common, entryPoints: [file('./agent-checks.ts')], platform: 'neutral', mainFields: ['module', 'main'], format: 'iife', target: 'es2022', minifySyntax: true, minifyWhitespace: true,
    plugins: [{ name: 'only-what-is-used', setup(own) {
      own.onLoad({ filter: /.*/, namespace: 'nothing' }, () => ({ contents: 'export {};' }));
      own.onResolve({ filter: /.*/ }, async ({ path, kind, importer, resolveDir, pluginData }) => {
        if (pluginData === 'resolving' || kind === 'entry-point') return;
        // The names React exports, which only a template's imports are compared with, and zod's messages in other languages.
        if (path === 'react' || (path.endsWith('/locales/index.js') && importer.includes('/zod/'))) return { path, namespace: 'nothing', sideEffects: false };
        if (!/^[./]/.test(path) && !path.startsWith('zod')) return { path, external: true, sideEffects: false };
        return { ...await own.resolve(path, { kind, importer, resolveDir, pluginData: 'resolving' }), sideEffects: false };
      });
    } }],
  });
  const needed = Object.values(result.metafile.outputs).flatMap(({ imports }) => imports.map(({ path }) => path));
  if (needed.length) throw new Error('mac/web/agent-checks.ts must not need ' + needed.join(', ') + ', which JavaScriptCore does not have.');
  return result;
}

async function build() {
  const bundle = await esbuild();
  const started = Date.now();
  const [backend, pageHost, agentChecks] = await Promise.all([
    bundle({
      ...common,
      entryPoints: [file('../service/session.ts')],
      platform: 'node',
      format: 'esm',
      target: 'node22',
      // npm packages (yaml, zod, react, sharp, ...) stay external and resolve from the repository's node_modules.
      packages: 'external',
      // desktop/photos-library.ts loads the ImageIO addon with require(join(__dirname, 'native', 'photos.node')).
      // It is built into .build/desktop/native, so give the ESM bundle the CommonJS names it expects, with
      // __dirname pointing at that folder.
      banner: {
        js: [
          "import { createRequire as __nodeCreateRequire } from 'node:module';",
          "import { fileURLToPath as __nodeFileURLToPath } from 'node:url';",
          "const __filename = __nodeFileURLToPath(import.meta.url);",
          "const __dirname = __nodeFileURLToPath(new URL('../../.build/desktop', import.meta.url));",
          "const require = __nodeCreateRequire(import.meta.url);",
        ].join('\n'),
      },
    }),
    bundle({ ...common, entryPoints: [file('./page-host.ts')], platform: 'browser', format: 'iife', target: 'es2022' }),
    bundleAgentChecks(bundle),
  ]);
  // Whole or not at all: another launch may be reading them.
  await rm(record, { force: true });
  for (const [path, result] of [[backendBundle, backend], [pageHostBundle, pageHost], [agentChecksBundle, agentChecks]]) {
    const partial = path.replace(/(\.\w+)$/, '.' + process.pid + '$1');
    await writeFile(partial, result.outputFiles[0].contents);
    await rename(partial, path);
  }
  const inputs = [...new Set([...settings, ...Object.keys(backend.metafile.inputs), ...Object.keys(pageHost.metafile.inputs),
    ...Object.keys(agentChecks.metafile.inputs).filter((path) => !path.startsWith('nothing:'))])];
  // A source written while it was read here may be in the bundle as it was before.
  const written = await Promise.all(inputs.map(async (path) => (await stat(resolve(root, path))).mtimeMs));
  if (written.some((time) => time >= started)) return;
  const marks = await Promise.all([...inputs, ...[backendBundle, pageHostBundle, agentChecksBundle].map((path) => relative(root, path))]
    .map(async (path) => [path, await mark(resolve(root, path))]));
  const partial = record + '.' + process.pid;
  await writeFile(partial, JSON.stringify(Object.fromEntries(marks)));
  await rename(partial, record);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv[2] === 'agent-checks') await writeFile(process.argv[3], (await bundleAgentChecks(await esbuild())).outputFiles[0].contents);
  else await build();
}
