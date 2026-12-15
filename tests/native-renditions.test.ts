import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createRequire } from 'node:module';
import { mkdir, mkdtemp, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import sharp from 'sharp';
import { photoDetails, photoFile } from '../desktop/photos';
import { renderedNatively } from '../desktop/photo-decode';
import { providePhotosLibrary } from '../desktop/photos-library';
import type { PhotosLibrary } from '../desktop/photos-library';

async function pixel(file: string, left: number, top: number) {
  return [...await sharp(file).ensureAlpha().extract({ left, top, width: 1, height: 1 }).raw().toBuffer()];
}
const colour = ([r, g, b]: number[]) => r > 180 && b < 80 ? 'red' : b > 180 && r < 80 ? 'blue' : 'other';
const photoOf = async (original: string, cache: string) => ({ ...await photoDetails(original), original, cache });

test('editor thumbnails and previews of JPEG, WebP and PNG are made directly by ImageIO with sharp-equivalent results (#518)', { skip: process.platform !== 'darwin' }, async (t) => {
  // Imported from where it is, not bundled, so it finds desktop/native/photos.mm.
  const script = pathToFileURL(resolve('scripts/build-mac-header.mjs')).href;
  const { buildPhotos } = await import(script) as { buildPhotos: (destination: string) => Promise<void> };
  const addon = await mkdtemp(join(tmpdir(), 'if-photos-addon-'));
  await buildPhotos(addon);
  providePhotosLibrary(createRequire(import.meta.url)(join(addon, 'native', 'photos.node')));
  t.after(async () => { providePhotosLibrary(null); await rm(addon, { recursive: true, force: true }); });
  const root = await realpath(await mkdtemp(join(tmpdir(), 'if-native-renditions-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  const cache = join(root, 'cache');
  await mkdir(cache);

  // JPEG, plus an EXIF-oriented copy: left half red, right half blue, stored with orientation 6 (90° clockwise).
  const jpeg = join(root, 'photo.jpg');
  const halves = () => sharp({ create: { width: 400, height: 200, channels: 3, background: 'red' } })
    .composite([{ input: { create: { width: 200, height: 200, channels: 3, background: 'blue' } }, left: 200, top: 0 }]);
  await halves().jpeg().toFile(jpeg);
  const turned = join(root, 'oriented.jpg');
  await halves().withMetadata({ orientation: 6 }).jpeg().toFile(turned);
  assert.equal(renderedNatively(jpeg), true);
  assert.equal(renderedNatively(turned), true);
  assert.equal(renderedNatively(join(root, 'photo.avif')), false, 'AVIF stays with sharp');

  const plain = await photoOf(jpeg, cache);
  const thumb = await sharp(await photoFile(plain, 'thumb')).metadata();
  assert.deepEqual([thumb.width, thumb.height], [240, 120]);
  const preview = await photoFile(plain, 'preview');
  assert.deepEqual([(await sharp(preview).metadata()).width, (await sharp(preview).metadata()).height], [400, 200], 'never enlarged');
  // Mirrored first, then turned clockwise, as sharp does.
  const right = await photoFile(plain, 'preview', undefined, 1, { rotation: 90, mirror: false });
  const mirrored = await photoFile(plain, 'preview', undefined, 1, { rotation: 90, mirror: true });
  const corner = async (file: string, top: 'top' | 'bottom') => {
    const { width, height } = await sharp(file).metadata();
    return { width, height, colour: colour(await pixel(file, 2, top === 'top' ? 2 : height! - 3)) };
  };
  assert.deepEqual(await corner(right, 'top'), { width: 200, height: 400, colour: 'red' });
  assert.deepEqual(await corner(right, 'bottom'), { width: 200, height: 400, colour: 'blue' });
  assert.deepEqual(await corner(mirrored, 'top'), { width: 200, height: 400, colour: 'blue' }, 'mirrored before it is turned');

  // EXIF orientation: the stored 400 × 200 photo displays upright as 200 × 400, red above blue.
  const oriented = await photoOf(turned, cache);
  assert.deepEqual([oriented.width, oriented.height], [200, 400]);
  const orientedThumb = await photoFile(oriented, 'thumb');
  const orientedMeta = await sharp(orientedThumb).metadata();
  assert.deepEqual([orientedMeta.width, orientedMeta.height], [120, 240]);
  assert.equal(colour(await pixel(orientedThumb, 60, 5)), 'red');
  assert.equal(colour(await pixel(orientedThumb, 60, 235)), 'blue');
  const orientedPreview = await photoFile(oriented, 'preview');
  assert.deepEqual([(await sharp(orientedPreview).metadata()).width, (await sharp(orientedPreview).metadata()).height], [200, 400]);
  assert.equal(colour(await pixel(orientedPreview, 100, 5)), 'red');
  assert.equal(colour(await pixel(orientedPreview, 100, 395)), 'blue');

  // Display P3 converts to sRGB on the way out, as sharp's withIccProfile('srgb') does.
  const p3 = join(root, 'p3.jpg');
  await sharp({ create: { width: 100, height: 100, channels: 3, background: { r: 30, g: 200, b: 60 } } })
    .withIccProfile('p3').jpeg({ quality: 100 }).toFile(p3);
  const p3Photo = await photoOf(p3, cache);
  const p3Preview = await photoFile(p3Photo, 'preview');
  const p3Meta = await sharp(p3Preview).metadata();
  assert.equal(p3Meta.format, 'jpeg');
  assert.equal(p3Meta.space, 'srgb');
  const converted = await pixel(p3Preview, 50, 50);
  assert.ok(Math.abs(converted[0] - 30) < 5 && Math.abs(converted[1] - 200) < 5 && Math.abs(converted[2] - 60) < 5, 'P3 green becomes the same sRGB colour: ' + converted.join(','));

  // WebP.
  const webp = join(root, 'photo.webp');
  await sharp({ create: { width: 300, height: 200, channels: 3, background: 'teal' } }).webp({ lossless: true }).toFile(webp);
  assert.equal(renderedNatively(webp), true);
  const webpPhoto = await photoOf(webp, cache);
  const webpPreview = await photoFile(webpPhoto, 'preview');
  const webpMeta = await sharp(webpPreview).metadata();
  assert.equal(webpMeta.format, 'jpeg');
  assert.deepEqual([webpMeta.width, webpMeta.height], [300, 200]);

  // A PNG with alpha keeps its transparency in a PNG rendition.
  const alpha = join(root, 'alpha.png');
  const rgba = Buffer.alloc(100 * 100 * 4);
  for (let y = 0; y < 100; y++) for (let x = 0; x < 100; x++) {
    if (x >= 50) { const at = (y * 100 + x) * 4; rgba[at] = 255; rgba[at + 3] = 255; }
  }
  await sharp(rgba, { raw: { width: 100, height: 100, channels: 4 } }).png().toFile(alpha);
  const alphaPhoto = await photoOf(alpha, cache);
  assert.equal(alphaPhoto.alpha, true);
  const alphaRendition = await photoFile(alphaPhoto, 'thumb');
  const alphaMeta = await sharp(alphaRendition).metadata();
  assert.equal(alphaMeta.format, 'png');
  assert.equal(alphaMeta.hasAlpha, true);
  assert.deepEqual([alphaMeta.width, alphaMeta.height], [100, 100], 'never enlarged');
  assert.equal((await pixel(alphaRendition, 10, 10))[3], 0);
  assert.deepEqual(await pixel(alphaRendition, 90, 10), [255, 0, 0, 255]);
});

test('an editor rendition ImageIO cannot make falls back to sharp', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'if-native-fallback-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  const cache = join(root, 'cache');
  await mkdir(cache);
  const original = join(root, 'photo.png');
  await sharp({ create: { width: 400, height: 200, channels: 3, background: 'red' } }).png().toFile(original);
  const photo = await photoOf(original, cache);
  providePhotosLibrary({ rendition: async () => { throw new Error('ImageIO cannot read this file'); } } as unknown as PhotosLibrary);
  t.after(() => providePhotosLibrary(null));
  const thumb = await photoFile(photo, 'thumb');
  const metadata = await sharp(thumb).metadata();
  assert.equal(metadata.format, 'jpeg');
  assert.deepEqual([metadata.width, metadata.height], [240, 120]);
  assert.equal(colour(await pixel(thumb, 120, 60)), 'red');
});
