// Bundles sheet-editor.tsx, the page of a book's window, into sheet-editor.generated.js and .css, and presentation-bridge.ts for the page that presents a book into
// presentation-bridge.generated.js (all git-ignored). mac/bundle.sh runs this,
// for a release build with `--release`: the page then has no `window.__imageflowSheetTest`, with which the checks (mac/checks) read it (sheet/testHook.ts).
import { rename, writeFile } from 'node:fs/promises';
import { build as bundle } from 'esbuild';
import { fileURLToPath, pathToFileURL } from 'node:url';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
const presentationBundle = file('./presentation-bridge.generated.js');
const sheetEditorBundle = file('./sheet-editor.generated.js');

const common = { bundle: true, write: false, logLevel: 'warning', absWorkingDir: root };

async function build(release) {
  const [presentation, sheetEditor] = await Promise.all([
    bundle({ ...common, entryPoints: [file('./presentation-bridge.ts')], platform: 'browser', format: 'iife', target: 'es2022' }),
    // As Vite builds the editor app: React for production, and no profile of the development server.
    bundle({ ...common, entryPoints: [file('./sheet-editor.tsx')], outfile: sheetEditorBundle, platform: 'browser', format: 'iife', target: 'es2022', jsx: 'automatic', minify: true,
      define: { 'process.env.NODE_ENV': '"production"', 'import.meta.env.IMAGEFLOW_PROFILE': 'undefined', 'import.meta.env.DEV': 'false',
        __IMAGEFLOW_TEST_HOOK__: String(!release) },
      loader: { '.woff2': 'dataurl', '.woff': 'dataurl', '.svg': 'dataurl', '.png': 'dataurl' } }),
  ]);
  const files = [[presentationBundle, presentation.outputFiles[0]],
    ...sheetEditor.outputFiles.map((output) => [output.path.endsWith('.css') ? sheetEditorBundle.replace(/\.js$/, '.css') : sheetEditorBundle, output])];
  // Whole or not at all: another build may be reading them.
  for (const [path, output] of files) {
    const partial = path.replace(/(\.\w+)$/, '.' + process.pid + '$1');
    await writeFile(partial, output.contents);
    await rename(partial, path);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await build(process.argv[2] === '--release');
}
