// The made-up books. All start from the starter sample and are changed so that the rules meet what the samples lack.
import { clone, pretty } from './shared';
import type { Book, Json } from './shared';

const walk = (value: Json, visit: (object: Json) => void) => {
  if (Array.isArray(value)) value.forEach((v) => walk(v, visit));
  else if (value && typeof value === 'object') { visit(value); Object.values(value).forEach((v) => walk(v, visit)); }
};

/** The starter rewritten so that it holds what a byte-exact port has to survive: keys a JavaScript object reorders, keys
 * of a newer version at every level, numbers and characters written in other ways, photos that are no files. */
export function quirks(starter: Book): Book {
  const project = JSON.parse(starter.project), photos: Json = JSON.parse(starter.photos);
  // Identifiers that JavaScript orders as integers (ascending, before every other key), not by insertion.
  const spreadIDs: Json = { coast: '100', weather: '20', water: '3', arriving: '007', road: '4294967295', frames: '4294967294' };
  const photoIDs: Json = { aurora: '10', segla: '9', shore: '2', peaks: '1' }, textIDs: Json = { arrival: '10', notebook: '9' };
  const raw = (text: string) => '@@RAW:' + text + '@@';
  const rename = (map: Json, object: Json) => Object.fromEntries(Object.entries(object).map(([k, v]) => [map[k] ?? k, v]));
  project.texts = rename(textIDs, project.texts);
  let index: Json = rename(photoIDs, photos);
  walk(project, (o) => {
    if (spreadIDs[o.id]) o.id = spreadIDs[o.id];
    if (photoIDs[o.photo]) o.photo = photoIDs[o.photo];
    if (textIDs[o.text]) o.text = textIDs[o.text];
  });

  project.title = '  Along the coast – “quirks”  ';
  project.futureRoot = { list: [1, 2.5, null, true, 'x'], nested: { a: raw('1.0'), b: raw('1e2'), c: raw('1E+21'), d: raw('1e-7'), e: raw('12345678901234567890'), f: raw('-0'), g: raw('0.1e1') } };
  project['2030'] = 'a key that comes first';
  project.template.channel = 'beta';
  project.params = { theme: 'dark' };
  Object.assign(project.spreads[0], { futureSpread: { keep: 'me' }, note: 'tab\there "quoted" back\\slash slash/ \u0001 \u007f \u2028 \u00e9 😀' });
  for (const spread of project.spreads) for (const box of Object.values<Json>(spread.boxes ?? {})) if (box.photo) { box.futureBox = [3, 2, 1]; break; }
  walk(project, (o) => { if (typeof o.centerX === 'number') Object.assign(o, { centerX: raw('8.2e-1'), zoom: raw('1.60'), futureCrop: raw('1.0') }); });
  const [first, { path, ...rest }] = Object.entries<Json>(index)[0];
  index = { ...index, [first]: { ...rest, path, credit: 'Photo: Zoë “Z” Åström 😀 \u00a0', linked: false, futureExif: { make: 'X', exposure: raw('0.0125'), iso: 100 } } };
  // Photos that are no files (book format 4), with a key this version does not know.
  index.lr1 = { title: 'From a catalog', lightroom: { catalog: '0123abcd-4567-89ef', uuid: 'ABCDEF01-2345-6789', name: 'IMG_0001.CR3', extra: [1] }, caption: 'c' };
  index.ph1 = { photos: { cloud: 'AbCdEfGh12345:abc:xyz', local: 'ABCD1234-0000/L0/001', name: 'x.heic' }, futureKey: raw('1.50') };

  // Tabs for the project, one compact line for the photos, and \u escapes for everything that is not ASCII.
  const write = (value: unknown, indent?: string) => JSON.stringify(value, null, indent).replace(/"@@RAW:(.*?)@@"/g, (_, text) => text);
  const escaped = (text: string, upper = false) => text.replace(/[^\x00-\x7f]/g, (c) => { const hex = c.charCodeAt(0).toString(16).padStart(4, '0'); return '\\u' + (upper ? hex.toUpperCase() : hex); });
  return { name: 'quirks', project: escaped(write(project, '\t')) + '\r\n', photos: escaped(write(index), true), template: starter.template };
}

/** Photo sets, spreads shown as pages, turned pictures, a cover, content set aside, and a parameter of every type. */
export function everything(starter: Book): Book {
  const project = JSON.parse(starter.project), template = clone(starter.template), photos = Object.keys(JSON.parse(starter.photos));
  const parameters = {
    flag: { type: 'boolean', label: 'Flag', default: false }, ratio: { type: 'number', label: 'Ratio', default: 0.5, min: 0, max: 1 }, free: { type: 'number', label: 'Free', default: 0 },
    count: { type: 'integer', label: 'Count', default: 2, min: 1, max: 12 }, accent: { type: 'color', label: 'Accent', default: '#aabbcc' }, choice: { type: 'enum', label: 'Choice', default: 'a', options: ['a', 'b', 'c d'] },
    day: { type: 'date', label: 'Day', default: '2026-01-01', min: '2025-01-01', max: '2027-12-31' }, track: { type: 'file', label: 'Track', default: '', accept: ['.gpx'] }, chart: { type: 'file', label: 'Chart', default: '', accept: ['.csv', '.json'] },
    caption: { type: 'string', label: 'Caption', default: '', maxLength: 20, markdown: 'inline' }, plain: { type: 'string', label: 'Plain', default: '' },
    stops: { type: 'list', label: 'Stops', default: [], min: 1, max: 3, item: { name: { type: 'string', label: 'Name', default: '', maxLength: 12 }, km: { type: 'number', label: 'Kilometres', default: 0, min: 0 }, date: { type: 'date', label: 'Date', default: '2026-01-01' } } },
  };
  Object.assign(template.parameters, parameters);
  template.spreads.everything = { label: 'Everything', span: 'page', parameters, elements: { chart: { label: 'Chart', parameters } },
    boxes: { hero: { type: 'photo', label: 'Photo', parameters }, body: { type: 'markdown', label: 'Text', parameters }, strip: { type: 'photoSet', label: 'Strip', max: 3, parameters }, more: { type: 'photoSet', label: 'More', parameters: {} } } };
  template.spreads.everythingSpread = { ...template.spreads.everything, label: 'Everything wide', span: 'spread' };
  template.spreads.leftOnly = { ...template.spreads.photo, label: 'Left only', sides: ['left'] };
  template.spreads.dayByDayPage.boxes.days.max = 4;

  let taken = 0;
  const photo = (more = {}) => ({ photo: photos[taken++ % photos.length], params: {}, ...more });
  const set = (id: string, count: number) => { const keys = Array.from({ length: count }, (_, n) => id + '-' + String(taken + n).padStart(8, 'k')); return { sets: { [id]: keys }, boxes: Object.fromEntries(keys.map((key) => [key, photo()])) }; };
  const items = (...names: string[]) => { const keys = names.map((name) => 'days-' + name.padEnd(8, 'x')); return { sets: { days: keys }, boxes: Object.fromEntries(keys.map((key) => [key, photo()])) }; };
  const state = (definition: string, more: Json = {}) => ({ definition, params: {}, elements: {}, ...more, boxes: more.boxes ?? {} });
  const page = state('everything', { params: { flag: true, count: 5, caption: 'A *short* one', stops: [{ id: 'a', name: 'Bodø', km: 12.5 }] }, elements: { chart: { params: { ratio: 0.25 } } } });
  const strip = set('strip', 3), crop = { wide: { centerX: .25, centerY: .5, zoom: 1.5 } };
  project.spreads.splice(3, 0,
    { id: 'days', ...state('dayByDay', set('days', 5)) },
    { id: 'days-page', ...state('dayByDayPage', set('days', 4)) },
    { id: 'days-over', ...state('dayByDayPage', set('days', 6)) },
    { id: 'every', ...page, sets: strip.sets, boxes: { ...strip.boxes, hero: photo({ crops: crop, focus: { centerX: .1, centerY: .9 }, rotation: 90, mirror: true, params: { ratio: 1 } }), body: { text: Object.keys(project.texts)[0], params: { plain: 'x' } } } },
    { id: 'pages', ...state('opener'), boxes: { hero: photo() }, split: true, pages: { left: state('photo', { boxes: { hero: photo({ rotation: 180 }) } }), right: state('dayByDayPage', set('days', 2)) } },
    { id: 'half', ...state('panorama'), split: true, pages: { right: state('everything', { ...set('strip', 1) }) } },
    { id: 'aside', ...state('photo', { boxes: { hero: photo() } }), displaced: [{ from: 'spread', box: 'third', state: photo({ crops: crop }) }, { from: 'left', box: 'body', state: { text: Object.keys(project.texts)[1], params: {} } }] },
    // Items of the same keys in all three states, content in boxes of the other kind, and sources the book does not list.
    { id: 'clash', ...state('dayByDay', items('one', 'two')), pages: { left: state('dayByDayPage', items('two', 'three')), right: state('dayByDayPage', items('one', 'four')) } },
    { id: 'odd', ...state('everything', { boxes: { hero: { text: Object.keys(project.texts)[0], params: {} }, body: photo() } }) },
    { id: 'unlisted', ...state('everything', { boxes: { hero: { photo: 'no_photo', params: {} }, body: { text: 'no_text', params: {} } } }) });
  project.cover = { definition: Object.keys(template.coverLayouts)[0], params: {}, boxes: {}, elements: {} };
  const files = { ...project.files, table: 'files/table.csv' };
  return { name: 'everything', project: pretty({ ...project, files, bookId: '11111111-2222-4333-8444-555555555555' }), photos: starter.photos, template };
}

/** The starter without a cover, so that the book format follows what the spreads hold, from 1 on. `inside-covers` has no
 * single pages; with `single-pages` the book opens on a whole spread, which such a format does not allow, so that a
 * switch to a page layout there renumbers the pages after it. */
export function coverless(starter: Book, ends: 'inside-covers' | 'single-pages'): Book {
  const project = JSON.parse(starter.project), template = clone(starter.template);
  for (const key of ['coverFormats', 'coverLayouts']) delete template[key];
  template.format.structure = { ...template.format.structure, facingPages: true, delivery: 'pages', ends };
  template.structures[template.formatId] = template.format.structure;
  if (ends === 'single-pages') Object.assign(project.spreads[0], { definition: 'panorama', boxes: {} });
  return { name: ends, project: pretty(project), photos: starter.photos, template };
}

/** The starter as a book of single sheets, without facing pages, in a print format its template does not have. So it is
 * not completed with a cover, although the commands know the cover layouts of the template's own format. */
export function singleSheets(starter: Book): Book {
  const project = JSON.parse(starter.project), template = clone(starter.template);
  template.format.structure = { ...template.format.structure, facingPages: false };
  template.structures[template.formatId] = template.format.structure;
  return { name: 'single-sheets', project: pretty({ ...project, format: 'no_such_format' }), photos: starter.photos, template };
}

/** The starter's middle spreads repeated, each time with photos, texts and IDs of their own; the photo index is filled up with photos no spread shows. */
export function large(starter: Book, spreadCount = 400, photoCount = 10_000): Book {
  const source = JSON.parse(starter.project), sourcePhotos = JSON.parse(starter.photos), names = Object.keys(sourcePhotos);
  const photos: Json = {}, texts: Json = {};
  let taken = 0;
  const addPhoto = (original?: string) => {
    const id = 'p' + String(++taken).padStart(5, '0'), from = sourcePhotos[original ?? names[taken % names.length]];
    photos[id] = { ...from, path: 'photos/' + id + '.jpg', title: (from.title ?? 'Photo') + ' ' + taken };
    return id;
  };
  const copy = (value: Json, repeat: number): Json => {
    if (Array.isArray(value)) return value.map((v) => copy(v, repeat));
    if (!value || typeof value !== 'object') return value;
    return Object.fromEntries(Object.entries<Json>(value).map(([key, v]) => {
      if (key === 'photo' && typeof v === 'string') return [key, addPhoto(v)];
      if (key === 'text' && typeof v === 'string') { texts[v + '-' + repeat] = source.texts[v]; return [key, v + '-' + repeat]; }
      return [key, copy(v, repeat)];
    }));
  };
  const middle = source.spreads.slice(1, -1), spreads = [copy(source.spreads[0], 0)];
  for (let n = 0; spreads.length < spreadCount - 1; n++) { const repeat = Math.floor(n / middle.length) + 1, base = middle[n % middle.length]; spreads.push({ ...copy(base, repeat), id: base.id + '-' + repeat }); }
  spreads.push(copy(source.spreads.at(-1), 0));
  while (taken < photoCount) addPhoto();
  return { name: 'large', project: pretty({ ...source, title: 'Large synthetic book', texts, spreads }), photos: pretty(photos), template: starter.template };
}
