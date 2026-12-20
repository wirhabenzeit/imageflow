import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { build } from 'esbuild';
import { swiftFor, swiftPath } from './service-protocol-swift.mjs';

// The app's Swift types of the messages it exchanges with the document service, written from the schema. The file is
// checked in; tests/service-protocol.test.ts fails while it is out of date.
const result = await build({ entryPoints: ['src/service-protocol.ts'], bundle: true, write: false, platform: 'node', format: 'esm' });
const { protocolDocument } = await import('data:text/javascript;base64,' + Buffer.from(result.outputFiles[0].text).toString('base64'));
const swift = swiftFor(protocolDocument());
if (process.argv.includes('--check')) {
  // The build only checks: were it to write, a stale file would be made current before any test could see it.
  if (await readFile(swiftPath, 'utf8').catch(() => '') !== swift) {
    console.error(swiftPath + ' is out of date with src/service-protocol.ts. Run `npm run generate:protocol` and commit the result.');
    process.exit(1);
  }
} else {
  await mkdir(dirname(swiftPath), { recursive: true });
  await writeFile(swiftPath, swift);
}
