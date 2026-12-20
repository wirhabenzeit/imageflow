import { mkdir, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { build } from 'esbuild';
import { swiftFor, swiftPath } from './service-protocol-swift.mjs';

// The app's Swift types of the messages it exchanges with the document service, written from the schema. The file is
// checked in; tests/service-protocol.test.ts fails while it is out of date.
const result = await build({ entryPoints: ['src/service-protocol.ts'], bundle: true, write: false, platform: 'node', format: 'esm' });
const { protocolDocument } = await import('data:text/javascript;base64,' + Buffer.from(result.outputFiles[0].text).toString('base64'));
await mkdir(dirname(swiftPath), { recursive: true });
await writeFile(swiftPath, swiftFor(protocolDocument()));
