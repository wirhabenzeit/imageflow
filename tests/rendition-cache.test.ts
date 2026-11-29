import assert from 'node:assert/strict';
import { test } from 'node:test';
import { lstat, mkdir, mkdtemp, readFile, readdir, realpath, rm, symlink, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import sharp from 'sharp';
import { configureRenditionCache, pruneRenditions, renditionCacheFor } from '../desktop/rendition-cache';
import { photoDetails, photoFile } from '../desktop/photos';

test('editor renditions survive relaunch while check caches remain private, and oldest renditions are bounded', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-renditions-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  const cache = join(root, 'persistent');
  await configureRenditionCache('launch-one', cache);
  assert.equal(renditionCacheFor('private-check'), 'private-check');
  const original = join(root, 'photo.jpg');
  await sharp({ create: { width: 400, height: 300, channels: 3, background: 'teal' } }).jpeg().toFile(original);
  const photo = { ...await photoDetails(original), original, cache: renditionCacheFor('launch-one') };
  const first = await photoFile(photo, 'thumb');
  const info = await lstat(first);
  await configureRenditionCache('launch-two', cache);
  const second = await photoFile({ ...photo, cache: renditionCacheFor('launch-two') }, 'thumb');
  assert.equal(first, second);
  assert.equal((await lstat(second)).ino, info.ino, 'Reopening reuses the already rendered file');
  const old = join(cache, 'a'.repeat(64) + '-preview.jpg');
  await writeFile(old, 'old preview'); await utimes(old, 1, 1);
  await mkdir(join(cache, '.render-in-progress'));
  await writeFile(join(cache, 'unrelated'), 'keep');
  const alias = join(cache, 'b'.repeat(64) + '-thumb.jpg');
  await symlink(original, alias);
  await pruneRenditions(cache, info.size);
  assert.equal((await readdir(cache)).includes('a'.repeat(64) + '-preview.jpg'), false);
  assert.equal((await lstat(first)).ino, info.ino);
  assert.ok((await lstat(alias)).isSymbolicLink());
  assert.ok((await lstat(join(cache, '.render-in-progress'))).isDirectory());
  assert.equal(await readFile(join(cache, 'unrelated'), 'utf8'), 'keep');
});

test('photos on screen are rendered before queued background renditions, also when already queued', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-priority-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  const photos = await Promise.all(Array.from({ length: 22 }, async (_, i) => {
    const original = join(root, 'photo-' + i + '.jpg');
    await sharp({ create: { width: 2400, height: 1600, channels: 3, background: { r: i * 10, g: 80, b: 120 } } }).jpeg().toFile(original);
    return { ...await photoDetails(original), original, cache: join(root, 'cache') };
  }));
  const finished: string[] = [];
  const track = (name: string, work: Promise<string>) => work.then(() => { finished.push(name); });
  // A cover renders the whole book in the background; then the editor shows two photos, one of them already queued.
  const background = photos.slice(0, 20).map((photo, i) => track('background-' + i, photoFile(photo, 'preview', undefined, 2)));
  const screen = track('screen', photoFile(photos[21], 'preview', undefined, 0));
  const promoted = track('promoted', photoFile(photos[15], 'preview', undefined, 0));
  await Promise.all([...background, screen, promoted]);
  for (const name of ['screen', 'promoted']) {
    const later = finished.length - 1 - finished.indexOf(name);
    assert.ok(later >= 10, name + ' finished before only ' + later + ' background renditions: ' + finished.join(', '));
  }
});

test('a turned rendition is mirrored first, then turned clockwise, kept beside the upright one and pruned like it', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-turned-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  const cache = join(root, 'cache');
  const original = join(root, 'photo.png');
  // Left half red, right half blue.
  await sharp({ create: { width: 400, height: 200, channels: 3, background: 'red' } })
    .composite([{ input: { create: { width: 200, height: 200, channels: 3, background: 'blue' } }, left: 200, top: 0 }]).png().toFile(original);
  const photo = { ...await photoDetails(original), original, cache };
  const corner = async (file: string, where: 'top' | 'bottom') => {
    const { width, height } = await sharp(file).metadata();
    const { data } = await sharp(file).extract({ left: 0, top: where === 'top' ? 0 : height - 1, width: 1, height: 1 }).raw().toBuffer({ resolveWithObject: true });
    return { width, height, colour: data[0] > 128 ? 'red' : 'blue' };
  };
  const upright = await photoFile(photo, 'preview');
  const right = await photoFile(photo, 'preview', undefined, 1, { rotation: 90, mirror: false });
  const mirrored = await photoFile(photo, 'preview', undefined, 1, { rotation: 90, mirror: true });
  assert.notEqual(right, upright);
  assert.deepEqual(await corner(upright, 'top'), { width: 400, height: 200, colour: 'red' });
  assert.deepEqual(await corner(right, 'top'), { width: 200, height: 400, colour: 'red' }, 'the left edge turns to the top');
  assert.deepEqual(await corner(right, 'bottom'), { width: 200, height: 400, colour: 'blue' });
  assert.deepEqual(await corner(mirrored, 'top'), { width: 200, height: 400, colour: 'blue' }, 'mirrored before it is turned');
  // An export rendition is resampled to the turned picture's width, and a turned photo is never passed through.
  const jpeg = join(root, 'plain.jpg');
  await sharp({ create: { width: 400, height: 200, channels: 3, background: 'teal' } }).jpeg().toFile(jpeg);
  const plain = { ...await photoDetails(jpeg), original: jpeg, cache };
  assert.equal(plain.passthrough, true);
  assert.equal(await photoFile(plain, 'export'), jpeg);
  const turned = await photoFile(plain, 'export', 150, 1, { rotation: 270, mirror: false });
  assert.notEqual(turned, jpeg);
  assert.deepEqual((({ width, height }) => ({ width, height }))(await sharp(turned).metadata()), { width: 150, height: 300 });
  const full = await photoFile(plain, 'export', 200, 1, { rotation: 270, mirror: false });
  assert.deepEqual((({ width, height }) => ({ width, height }))(await sharp(full).metadata()), { width: 200, height: 400 }, 'the turned picture is 200 wide: not resampled');
  await pruneRenditions(cache, 0);
  assert.deepEqual((await readdir(cache)).filter((name) => /\.(jpg|png)$/.test(name)), [], 'turned renditions are pruned with the others');
});
