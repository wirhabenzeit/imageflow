import { readFile, writeFile } from 'node:fs/promises';
import { build } from 'esbuild';
import { pageSwiftFor, pageSwiftPath as path } from './page-protocol-swift.mjs';

// The app's Swift types of the messages it exchanges with the editor page, written from their schema. The file is checked
// in; tests/page-channel.test.ts fails while it is out of date.
const source = 'src/page-protocol.ts';
const result = await build({ entryPoints: [source], bundle: true, write: false, platform: 'node', format: 'esm' });
const { pageProtocolDocument } = await import('data:text/javascript;base64,' + Buffer.from(result.outputFiles[0].text).toString('base64'));
const swift = pageSwiftFor(pageProtocolDocument());
if (!process.argv.includes('--check')) await writeFile(path, swift);
// The build only checks: were it to write, a stale file would be made current before any test could see it.
else if (await readFile(path, 'utf8').catch(() => '') !== swift) {
  console.error(path + ' is out of date with ' + source + '. Run `npm run generate:protocol` and commit the result.');
  process.exit(1);
}
