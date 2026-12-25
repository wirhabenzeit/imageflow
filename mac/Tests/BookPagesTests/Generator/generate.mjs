// Writes what the Electron app hands the pages of a small book, with the book, for BookPagesTests to compare (Fixtures/book.json), and what its font reader finds:
//
//   node mac/Tests/BookPagesTests/Generator/generate.mjs
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const outfile = fileURLToPath(new URL('../../../../.build/page-goldens/pages.mjs', import.meta.url));
await build({ entryPoints: [fileURLToPath(new URL('main.ts', import.meta.url))], outfile, bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning' });
process.exit(spawnSync(process.execPath, [outfile], { stdio: 'inherit', cwd: fileURLToPath(new URL('../../../../', import.meta.url)) }).status ?? 1);
