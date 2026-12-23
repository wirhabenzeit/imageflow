import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { createNodeBackend } from '../mac/service/backend';

// The native document service reloading a book changed from outside, seen from commands already on their way:
// mac/checks/outside-changes.mjs covers the worker process and the embedded page.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };

test('a command sent while an outside change loads queues behind the reload and knows the book moved', nightly, async (t) => {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-outside-')));
  const folder = join(work, 'Mine.imageflow');
  await cp(resolve('tests/compat/books/starter'), folder, { recursive: true });
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  // One hook, in this order: the book closes before its folder goes.
  t.after(async () => { await backend?.close(); await rm(work, { recursive: true, force: true }); });
  backend = await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: folder });

  type Reply = { value?: any; error?: string };
  const call = (method: string, ...args: unknown[]) => backend!.call(method, args) as Promise<Reply>;
  const before = (await call('currentProject')).value;
  const files = structuredClone({ project: before.project, photoIndex: before.photoIndex });
  files.project.title = 'From the editor';
  const text = join(work, 'captions.md');
  await writeFile(text, 'Imported\n');

  let queued: Promise<Reply[]> | undefined;
  const reloaded = new Promise<any>((done, failed) => {
    backend!.setJobListener((event) => {
      if (event.kind !== 'bookChanged') return;
      // The disk changed, and any sheet may be another one.
      if (!('error' in event.change)) assert.deepEqual([event.fromDisk, event.redraw], [true, undefined]);
      // The reload holds the book now: these wait for it.
      if ('building' in event.change) {
        queued = Promise.all([
          call('saveProject', before.id, files),
          call('sidebar', { op: 'move', sheet: 1, target: 2, spread: before.project.spreads[0].id, revision: before.id }),
          call('import', { op: 'files', paths: [text], mode: 'copy' }),
        ]);
      } else if ('error' in event.change) failed(new Error(event.change.error));
      else done(event.change.value);
    });
  });
  const projectPath = join(folder, 'project.json');
  const project = JSON.parse(await readFile(projectPath, 'utf8'));
  project.title = 'From outside';
  await writeFile(projectPath, JSON.stringify(project, null, 2) + '\n');

  const next = await reloaded;
  assert.notEqual(next.id, before.id);
  assert.equal(next.project.title, 'From outside');
  const [saved, moved, imported] = await queued!;
  assert.match(saved.error ?? '', /The book changed/);
  assert.match(moved.error ?? '', /The book changed/);
  // An import names no sheet and no revision: it lands on the reloaded book.
  assert.equal(imported.error, undefined);
  const after = (await call('currentProject')).value;
  assert.equal(after.project.title, 'From outside');
  assert.equal(Object.keys(after.project.texts).length, Object.keys(next.project.texts).length + 1);
});
