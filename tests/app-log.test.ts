import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { appLog, appLogWritten, configureAppLog, loggedStep } from '../desktop/app-log';

async function logged(run: (folder: string) => Promise<void>) {
  const folder = await mkdtemp(join(tmpdir(), 'if-app-log-'));
  configureAppLog(folder);
  try {
    await run(folder);
    await appLogWritten();
    return (await readFile(join(folder, 'app.log'), 'utf8')).split('\n').filter(Boolean);
  } finally { configureAppLog(undefined); await rm(folder, { recursive: true, force: true }); }
}

test('each step of a quit says when it started and how it ended, so one that never ends is the last line', async () => {
  let never: Promise<void> | undefined;
  const lines = await logged(async () => {
    appLog('quit: asked');
    assert.equal(await loggedStep('quit', 'stopping sync', async () => 7), 7);
    await assert.rejects(loggedStep('quit', 'closing books', async () => { throw Object.assign(new Error('The disk\nis gone.'), { code: 'EIO' }); }));
    never = loggedStep('quit', 'removing the cache', () => new Promise<void>(() => {}));
  });
  void never;
  assert.match(lines[0], /^\d{4}-\d\d-\d\dT\S+Z quit: asked$/);
  assert.match(lines[1], / quit: stopping sync …$/);
  assert.match(lines[2], / quit: stopping sync done in \d+\.\d\ds$/);
  assert.match(lines[4], / quit: closing books failed \(EIO: The disk is gone\.\) after \d+\.\d\ds$/);
  assert.match(lines.at(-1)!, / quit: removing the cache …$/);
  assert.equal(lines.length, 6);
});

test('a full log starts again and keeps the one before; without a folder nothing is written', async () => {
  appLog('nowhere');
  await appLogWritten();
  const lines = await logged(async (folder) => {
    await writeFile(join(folder, 'app.log'), 'x'.repeat(500_000));
    appLog('quit: asked');
    await appLogWritten();
    assert.equal((await readFile(join(folder, 'app.1.log'), 'utf8')).length, 500_000);
  });
  assert.equal(lines.length, 1);
  assert.match(lines[0], / quit: asked$/);
});
