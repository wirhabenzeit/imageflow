import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmod, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';

test('the Claude plugin starts the helper of the app, or the bridge of one that has none', async (t) => {
  const home = await mkdtemp(join(tmpdir(), 'imageflow plugin-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const program = async (app: string, name: string) => {
    const file = join(app, 'Contents', name);
    await mkdir(dirname(file), { recursive: true });
    await writeFile(file, '#!/bin/sh\necho "${0##*/}"; echo "node=$ELECTRON_RUN_AS_NODE"; for argument in "$@"; do echo "$argument"; done\n');
    await chmod(file, 0o755);
  };
  const run = (app: string) => spawnSync('/bin/sh', ['.claude-plugin/imageflow-mcp.sh'], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: home, IMAGEFLOW_APP: app } }).stdout.trim().split('\n');
  const connection = join(home, 'Library/Application Support/ImageFlow/mcp-connection.json');

  const electron = join(home, 'Electron.app'), native = join(home, 'Native.app');
  await program(electron, 'MacOS/ImageFlow');
  assert.deepEqual(run(electron), ['ImageFlow', 'node=1', join(electron, 'Contents/Resources/app.asar.unpacked/mcp-bridge.cjs'), '--connection', connection]);
  await program(native, 'MacOS/ImageFlow');
  await program(native, 'Helpers/imageflow-mcp');
  assert.deepEqual(run(native), ['imageflow-mcp', 'node=', '--connection', connection]);
});
