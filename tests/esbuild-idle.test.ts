import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { esbuildBuild, esbuildContext, esbuildIdleMs, esbuildTransform } from '../desktop/esbuild-idle';

// esbuild keeps a child process for the session; desktop/esbuild-idle.ts stops it when nothing has used it for a while
// and every later call must transparently start it again.

type Child = { pid: number; ppid: number; comm: string };

function esbuildChildren(): Child[] {
  const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,comm='], { encoding: 'utf8' }).split('\n');
  const children: Child[] = [];
  for (const row of rows) {
    const match = /^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(row);
    if (!match) continue;
    const child = { pid: Number(match[1]), ppid: Number(match[2]), comm: match[3] };
    if (child.ppid === process.pid && /esbuild/i.test(child.comm)) children.push(child);
  }
  return children;
}

async function waitFor(description: string, predicate: () => boolean, timeoutMs = 10_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  assert.fail('Timed out waiting for ' + description);
}

function idle(t: TestContext, ms: string) {
  const previous = process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = ms;
  t.after(() => {
    if (previous === undefined) delete process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
    else process.env.IMAGEFLOW_ESBUILD_IDLE_MS = previous;
  });
}

test('the idle delay defaults to 30 s and reads IMAGEFLOW_ESBUILD_IDLE_MS', (t) => {
  t.after(() => { delete process.env.IMAGEFLOW_ESBUILD_IDLE_MS; });
  delete process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  assert.equal(esbuildIdleMs(), 30_000);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = '75';
  assert.equal(esbuildIdleMs(), 75);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = 'not-a-number';
  assert.equal(esbuildIdleMs(), 30_000);
});

test('esbuild stops after idling and restarts for the next call', async (t) => {
  idle(t, '60');
  const first = await esbuildBuild({
    stdin: { contents: 'export const value: number = 1;', loader: 'ts' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(first.outputFiles[0].text, /var value = 1/);
  assert.ok(esbuildChildren().length > 0, 'esbuild service should be running after a build');
  await waitFor('the idle esbuild service to exit', () => esbuildChildren().length === 0);

  const second = await esbuildBuild({
    stdin: { contents: 'export const value: number = 2;', loader: 'ts' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(second.outputFiles[0].text, /var value = 2/);
  assert.ok(esbuildChildren().length > 0, 'a build after stop should restart the service');
  await waitFor('the restarted esbuild service to exit', () => esbuildChildren().length === 0);

  const transformed = await esbuildTransform('const answer: number = 42', { loader: 'ts', logLevel: 'silent' });
  assert.match(transformed.code, /const answer = 42/);
});

test('the idle timer never stops esbuild during a build', async (t) => {
  idle(t, '60');
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-esbuild-idle-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const entry = join(folder, 'slow.js');
  await writeFile(entry, 'export const slow = true;');
  const slow = esbuildBuild({
    entryPoints: [entry], write: false, bundle: true, logLevel: 'silent',
    plugins: [{ name: 'slow', setup(builder) {
      builder.onLoad({ filter: /slow\.js$/ }, async () => {
        await new Promise((resolve) => setTimeout(resolve, 400));
        return { contents: 'export const slow = true;', loader: 'js' };
      });
    } }],
  });
  const quick = await esbuildBuild({
    stdin: { contents: 'export const quick = true;', loader: 'js' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(quick.outputFiles[0].text, /var quick = true/);
  // The quick build finished but the slow one is still in flight: more than the idle delay passes before it ends.
  await new Promise((resolve) => setTimeout(resolve, 200));
  assert.ok(esbuildChildren().length > 0, 'esbuild must stay up while a build is in flight');
  const result = await slow;
  assert.match(result.outputFiles[0].text, /var slow = true/);
  await waitFor('the idle esbuild service to exit after the slow build', () => esbuildChildren().length === 0);
});

test('a live context keeps esbuild up until it is disposed', async (t) => {
  idle(t, '60');
  const context = await esbuildContext({
    stdin: { contents: 'export const value = 1;', loader: 'js' }, write: false, bundle: true, logLevel: 'silent',
  });
  t.after(() => context.dispose());
  await new Promise((resolve) => setTimeout(resolve, 200));
  assert.ok(esbuildChildren().length > 0, 'esbuild must stay up while a context exists');
  const rebuilt = await context.rebuild();
  assert.match(rebuilt.outputFiles[0].text, /var value = 1/);
  await context.dispose();
  await waitFor('esbuild to exit after its context was disposed', () => esbuildChildren().length === 0);
});
