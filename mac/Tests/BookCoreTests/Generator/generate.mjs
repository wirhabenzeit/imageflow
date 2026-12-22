// Writes the golden cases the Swift tests replay, from the TypeScript rules in src/ and the sample books. Run by hand:
//
//   node mac/Tests/BookCoreTests/Generator/generate.mjs                       all of Fixtures/
//   node mac/Tests/BookCoreTests/Generator/generate.mjs --large <folder>      a book of 400 spreads and 10,000 photos
//   node mac/Tests/BookCoreTests/Generator/generate.mjs --book <book folder> --name <name> --out <folder>
//
// The last two write outside the repository; the tests read such folders from IMAGEFLOW_BOOK_GOLDENS (mac/README.md).
// Never commit cases of a book that is not one of the samples or made up here.
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const outfile = fileURLToPath(new URL('../../../../.build/book-core-goldens/generate.mjs', import.meta.url));
await build({ entryPoints: [fileURLToPath(new URL('main.ts', import.meta.url))], outfile, bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning' });
process.exit(spawnSync(process.execPath, [outfile, ...process.argv.slice(2)], { stdio: 'inherit' }).status ?? 1);
