// Bundles session.ts and the backend.ts it serves from (which imports desktop/*.ts) for plain Node into
// backend.generated.mjs (git-ignored).
// worker.mjs runs this as a short-lived child process so esbuild's service does not stay in the worker.
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';

await build({
  entryPoints: [fileURLToPath(new URL('./session.ts', import.meta.url))],
  outfile: fileURLToPath(new URL('./backend.generated.mjs', import.meta.url)),
  bundle: true,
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
  logLevel: 'warning',
});
