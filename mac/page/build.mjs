// Bundles page-host.ts for the editor page into page-host.generated.js, and agent-checks.ts for the app's JavaScriptCore into
// agent-checks.generated.js (both git-ignored). `build.mjs agent-checks FILE` writes only the latter, there. mac/bundle.sh runs this.
import { rename, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
const common = { bundle: true, write: false, metafile: true, logLevel: 'warning', absWorkingDir: root };

/**
 * agent-checks.ts takes pure functions from modules of the Electron app that also import Node, sharp and React. No module does anything when it is imported,
 * so what is not used is left out with all it needs. The bundle must be free of packages: JavaScriptCore has none.
 */
async function bundleAgentChecks() {
  const result = await build({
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
  if (needed.length) throw new Error('mac/page/agent-checks.ts must not need ' + needed.join(', ') + ', which JavaScriptCore does not have.');
  return result.outputFiles[0].contents;
}

async function bundlePageHost() {
  return (await build({ ...common, entryPoints: [file('./page-host.ts')], platform: 'browser', format: 'iife', target: 'es2022' })).outputFiles[0].contents;
}
/** Whole or not at all: another build may be reading it. */
async function put(name, contents) {
  const partial = file(name + '.' + process.pid);
  await writeFile(partial, contents);
  await rename(partial, file(name));
}

if (process.argv[2] === 'agent-checks') await writeFile(process.argv[3], await bundleAgentChecks());
else await Promise.all([bundlePageHost().then((made) => put('page-host.generated.js', made)), bundleAgentChecks().then((made) => put('agent-checks.generated.js', made))]);
