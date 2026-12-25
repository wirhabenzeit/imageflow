import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { bundledFontCoverage, bundledFontNames } from '../../../../desktop/fonts';
import { photoMetadata, projectSummary, renderData } from '../../../../desktop/project';
import type { OpenProject } from '../../../../desktop/project';

import { photoIndexSchema, projectSchema, withBookFormat } from '../../../../src/project';
import { sourceEntries } from '../../../../src/source-locations';

const id = '11111111-2222-3333-4444-555555555555', scope = '99999999-2222-3333-4444-555555555555', hash = 'c'.repeat(64), digest = 'a'.repeat(64), key = 'b'.repeat(64);
const fact = (more: object) => ({ digest, width: 4000, height: 3000, verified: '2026-12-01T10:00:00.000Z', ...more });

// One photo in each state, and what the app reports of it.
const photosFile = {
  'ph-file': { path: 'photos/ph-0123456789ab-harbour.jpg', title: '', caption: 'The harbour' },
  'ph-loading': { photos: { cloud: 'ABCDEFGH:001:xyz', name: 'IMG_1.HEIC' } },
  'ph-offline': { lightroom: { catalog: 'CATALOG-0001', uuid: 'UUID-0000-0001', name: 'DSC_1.NEF' }, title: 'Mine' },
  'ph-elsewhere': { path: '/imageflow-unlocated/ph-elsewhere/a.jpg', linked: true },
  'ph-gone': { path: 'photos/gone.jpg' },
  '7': { photos: { cloud: 'ABCDEFGH:007:xyz' } },
};
const reports: Record<string, { state: string; problem?: string; outOfDate?: boolean; modified?: string; drawn: boolean; fact?: ReturnType<typeof fact> }> = {
  'ph-file': { state: 'available', modified: '2026-05-04T03:02:01.234Z', drawn: true, fact: fact({}) },
  'ph-loading': { state: 'pending', drawn: false, fact: fact({ width: 30, height: 20 }) },
  'ph-offline': { state: 'offline', problem: 'Lightroom Classic is not connected.', drawn: true, fact: fact({ captured: { dateTime: '2024-05-06T07:08:09', offset: '+02:00' }, location: { latitude: 47.1, longitude: 8.5 },
    camera: { make: 'Nikon', model: 'Z 6' }, provided: { title: 'Theirs', caption: 'Their caption' }, extra: { rating: 4, flag: 'pick', keywords: ['sea'] } }) },
  'ph-elsewhere': { state: 'unapproved', problem: 'Not approved on this Mac.', drawn: true, fact: fact({}) },
  'ph-gone': { state: 'missing', problem: 'Missing book file: photos/gone.jpg', drawn: false, fact: fact({}) },
  '7': { state: 'available', outOfDate: true, drawn: true, fact: fact({ captured: { dateTime: '2023-01-02T03:04:05', offset: null }, provided: { credit: 'Someone' }, extra: { favorite: true } }) },
};
const projectFile = { schemaVersion: 7, title: 'Tränen – "Quoted" \\ </script>', bookId: '01234567-0123-4123-8123-0123456789ab', template: { id: 'test', version: '1' }, params: {}, spreads: [],
  texts: { 'tx-own': 'texts/tx-0123456789ab-story.md', 'tx-lost': 'texts/lost.md' }, files: { 'fl-own': 'files/fl-0123456789ab-Track.GPX', 'fl-away': { path: '/elsewhere/data.csv', linked: true } } };
const contents = { 'texts/tx-0123456789ab-story.md': '# Über\n\nA line.\n' };

const photoIndex = photoIndexSchema.parse(photosFile), project = withBookFormat(projectSchema.parse(projectFile), photoIndex);
const photos = new Map(), unavailablePhotos: Record<string, unknown> = {}, sources: Record<string, unknown> = {};
const repairs: Record<string, string[]> = { offline: ['launch'], unapproved: ['locate', 'locate-folder'], missing: ['locate', 'locate-folder'] }, away: Record<string, string> = { offline: 'catalog', unapproved: 'other-mac' };
const sha = async (text: string) => (await import('node:crypto')).createHash('sha256').update(text).digest('hex');
for (const source of sourceEntries({ project, photoIndex })) {
  if (source.kind !== 'photo') continue;
  const report = reports[source.id], { captured, location, camera, provided, extra, width, height } = report.fact as Record<string, never>;
  if (report.drawn) photos.set(source.id, { ...photoMetadata(photoIndex[source.id], provided), width, height, captured, location, camera, provided, extra, key, estimatedCapture: captured ? undefined : report.modified });
  else unavailablePhotos[source.id] = report.fact;
  sources[source.key] = report.state === 'available' ? { ...source, state: 'available', ...(report.outOfDate ? { outOfDate: true } : {}), digest }
    : report.state === 'pending' ? { ...source, state: 'unreadable', pending: true, problem: 'The preview is still loading.', repairs: [] }
      : { ...source, state: report.state, problem: report.state === 'unapproved' ? 'Original on another Mac' : report.problem, cached: report.drawn, repairs: repairs[report.state], ...(report.drawn ? { away: away[report.state] } : {}) };
}
const entry = (name: string) => sourceEntries({ project, photoIndex }).find((one) => one.key === name)!;
Object.assign(sources, {
  'markdown:tx-own': { ...entry('markdown:tx-own'), state: 'available', digest: await sha(contents['texts/tx-0123456789ab-story.md']) },
  'markdown:tx-lost': { ...entry('markdown:tx-lost'), state: 'missing', problem: 'Missing book file: texts/lost.md', cached: false, repairs: ['locate', 'locate-folder'] },
  'file:fl-own': { ...entry('file:fl-own'), state: 'available', digest: await sha('<gpx/>') },
  'file:fl-away': { ...entry('file:fl-away'), state: 'missing', problem: 'Original missing: /elsewhere/data.csv', cached: true, repairs: ['locate', 'locate-folder'], away: 'mirror', mirrored: '2026-12-02T08:00:00.000Z' },
});
const font = 'inter-latin-400-normal.woff2', fontBytes = await readFile('sample/calendar/template/fonts/' + font);
const book = { folder: '/books/Small.imageflow', viewKey: 'view', project, photoIndex, photos, unavailablePhotos, sources, templateHash: hash,
  texts: { 'tx-own': contents['texts/tx-0123456789ab-story.md'] },
  files: { 'fl-own': { name: 'Track.GPX', extension: '.gpx', text: '<gpx/>' }, 'fl-away': { name: 'data.csv', extension: '.csv', text: 'a,b\n' } },
  assets: { files: new Map<string, Uint8Array>([['template.js', new Uint8Array()], ['template.css', new Uint8Array()], [font, fontBytes]]), urls: { 'assets/a b.png': 'a-1.png' }, warnings: ['A warning'], pictureScopes: { 'template/index.tsx': 'x' } },
} as unknown as OpenProject;
const sites = ['https://tiles.example.org'], route = { scope, epoch: 0 };
const { summary, data } = JSON.parse(JSON.stringify({ summary: projectSummary(book, id, route), data: { ...renderData(book, id, 'edit', sites, 'https://render', route), without: ['picker-components'] } })
  .replaceAll('imageflow://render', 'https://render')) as { summary: Record<string, unknown>; data: { template: { fonts: Record<string, unknown> } } };
const fonts = { coverage: bundledFontCoverage(book.assets.files)[font], names: bundledFontNames(book.assets.files) };
await mkdir('mac/Tests/BookPagesTests/Fixtures', { recursive: true });
await writeFile('mac/Tests/BookPagesTests/Fixtures/book.json', JSON.stringify({ given: { id, scope, hash, key, font, sites, project: JSON.stringify(projectFile), photos: JSON.stringify(photosFile), reports, contents }, summary, data, fonts }, null, 1) + '\n');
