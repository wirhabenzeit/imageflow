import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { build } from 'esbuild';
import { pageSwiftFor, pageSwiftPath, swiftFor, swiftPath } from './service-protocol-swift.mjs';

// The app's Swift types of the messages it exchanges with the document service and with the editor page, written from
// their schemas. The files are checked in; tests/mac-service-protocol.test.ts and tests/page-channel.test.ts fail while
// one is out of date.
async function schema(source) {
  const result = await build({ entryPoints: [source], bundle: true, write: false, platform: 'node', format: 'esm' });
  return await import('data:text/javascript;base64,' + Buffer.from(result.outputFiles[0].text).toString('base64'));
}
const service = 'src/service-protocol.ts', page = 'src/page-protocol.ts';
for (const { source, path, swift } of [
  { source: service, path: swiftPath, swift: swiftFor((await schema(service)).protocolDocument()) },
  { source: page, path: pageSwiftPath, swift: pageSwiftFor((await schema(page)).pageProtocolDocument()) },
]) {
  if (process.argv.includes('--check')) {
    // The build only checks: were it to write, a stale file would be made current before any test could see it.
    if (await readFile(path, 'utf8').catch(() => '') !== swift) {
      console.error(path + ' is out of date with ' + source + '. Run `npm run generate:protocol` and commit the result.');
      process.exit(1);
    }
  } else {
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, swift);
  }
}
