// See generate.mjs.
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { fixtureFiles } from './cases';

for (const { path, text, report } of fixtureFiles()) {
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, text);
  console.log(path, JSON.stringify({ ...report, bytes: Buffer.byteLength(text) }));
}
