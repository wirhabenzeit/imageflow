import assert from 'node:assert/strict';
import { test } from 'node:test';
import sharp from 'sharp';
import { photoIndexSchema } from '../src/project';
import { projectOperationsSchema } from '../src/project-operations';

type Exif = Parameters<ReturnType<typeof sharp>['withExif']>[0];
const jpeg = (exif?: Exif, width = 60, height = 40) => {
  const image = sharp({ create: { width, height, channels: 3, background: '#8a9' } }).jpeg();
  return (exif ? image.withExif(exif) : image).toBuffer();
};
const exifOf = async (exif?: Exif) => (await sharp(await jpeg(exif)).metadata()).exif;
const full: Exif = {
  IFD0: { Make: 'FUJIFILM', Model: 'X-T5' },
  IFD2: { DateTimeOriginal: '2024:06:01 18:20:30', OffsetTimeOriginal: '+02:00' },
  IFD3: { GPSLatitudeRef: 'N', GPSLatitude: '46/1 33/1 36/1', GPSLongitudeRef: 'E', GPSLongitude: '7/1 58/1 30/1' },
};

test('extracted fields are read-only: photos.json and set_photo_metadata reject writes instead of dropping them', () => {
  const parsed = photoIndexSchema.safeParse({ p1: { path: 'photos/a.jpg', captured: { dateTime: '2024-01-01T00:00:00', offset: null } } });
  assert.equal(parsed.success, false);
  assert.match(parsed.error!.issues[0].message, /captured is read from the photo file and is read-only/);
  assert.equal(photoIndexSchema.safeParse({ p1: { path: 'photos/a.jpg', caption: 'ok' } }).success, true);
  for (const values of [{ location: { latitude: 1, longitude: 2 } }, { camera: { make: 'X' } }]) {
    assert.equal(projectOperationsSchema.safeParse([{ op: 'set_photo_metadata', photo: 'p1', values }]).success, false);
  }
});
