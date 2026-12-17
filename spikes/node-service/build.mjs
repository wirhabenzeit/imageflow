// Bundles spikes/node-service/backend.ts (which imports desktop/*.ts) for plain Node.
// Loaded as a short-lived child process by worker.mjs so esbuild's service does not stay in the worker.
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';

const entry = fileURLToPath(new URL('./backend.ts', import.meta.url));
const outfile = fileURLToPath(new URL('./backend.generated.mjs', import.meta.url));

await build({
  entryPoints: [entry],
  outfile,
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node22',
  // Keep npm packages (yaml, zod, react, sharp, ...) external and resolved from the repo's node_modules.
  packages: 'external',
  // desktop/photos-library.ts loads the ImageIO addon with require(join(__dirname, 'native', 'photos.node')).
  // In the staged desktop build that addon lives in .build/desktop/native; give the ESM bundle the CommonJS
  // names it expects, with __dirname pointing at the staged folder rather than this spike source directory.
  banner: {
    js: [
      "import { createRequire as __nodeCreateRequire } from 'node:module';",
      "import { fileURLToPath as __nodeFileURLToPath } from 'node:url';",
      "const __filename = __nodeFileURLToPath(import.meta.url);",
      "const __dirname = __nodeFileURLToPath(new URL('../../.build/desktop', import.meta.url));",
      "const require = __nodeCreateRequire(import.meta.url);",
    ].join('\n'),
  },
  logLevel: 'warning',
});
