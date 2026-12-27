// Bundles page-host.ts for the editor page into page-host.generated.js, and agent-checks.ts for the app's JavaScriptCore into
// agent-checks.generated.js (both git-ignored). `build.mjs agent-checks FILE` writes only the last one, there. mac/bundle.sh runs this.
import { rename, writeFile } from 'node:fs/promises';
import { build as bundle } from 'esbuild';
import { fileURLToPath, pathToFileURL } from 'node:url';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
const pageHostBundle = file('./page-host.generated.js');
const agentChecksBundle = file('./agent-checks.generated.js');

const common = { bundle: true, write: false, metafile: true, logLevel: 'warning', absWorkingDir: root };

/**
 * agent-checks.ts takes pure functions from modules of the Electron app that also import Node, sharp and React. No module does anything when it is imported,
 * so what is not used is left out with all it needs. The bundle must be free of packages: JavaScriptCore has none.
 */
async function bundleAgentChecks() {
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
  const [pageHost, agentChecks] = await Promise.all([
    bundle({ ...common, entryPoints: [file('./page-host.ts')], platform: 'browser', format: 'iife', target: 'es2022' }),
    bundleAgentChecks(),
  ]);
  // Whole or not at all: another build may be reading them.
  for (const [path, result] of [[pageHostBundle, pageHost], [agentChecksBundle, agentChecks]]) {
    const partial = path.replace(/(\.\w+)$/, '.' + process.pid + '$1');
    await writeFile(partial, result.outputFiles[0].contents);
    await rename(partial, path);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv[2] === 'agent-checks') await writeFile(process.argv[3], (await bundleAgentChecks()).outputFiles[0].contents);
  else await build();
}
