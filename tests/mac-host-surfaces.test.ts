import assert from 'node:assert/strict';
import { after, test } from 'node:test';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createNodeBackend } from '../mac/service/backend';
import { capabilities } from '../src/runtime-exports';

// The native Mac app as a host (ADR 0016): the document service declares that it lacks `picker-components`, and only
// that, to the frame it reads the template in, to render frames and to the embedded page.

const work = await mkdtemp(join(tmpdir(), 'imageflow-mac-host-'));
const saved = { HOME: process.env.HOME, IMAGEFLOW_BOOK: process.env.IMAGEFLOW_BOOK };
// The service writes the Lightroom bridge file under the home folder: never the one a running ImageFlow reads.
process.env.HOME = join(work, 'home');
after(async () => {
  for (const [name, value] of Object.entries(saved)) {
    if (value === undefined) delete process.env[name];
    else process.env[name] = value;
  }
  await rm(work, { recursive: true, force: true });
});

// The service reads templates in its Chromium: these run with IMAGEFLOW_TEST_FULL=1 (nightly).
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };

const template = (requires: string[]) => `import { Choice, defineTemplate, mm, p, printFormat, Spread, capabilities } from 'imageflow';
const PaperEditor = () => <p>paper</p>;
const GridPicker = () => <Choice label="Columns" value={2} options={[{ value: 2, label: '2' }]} onChange={() => {}} />;
const seen = 'picker-components ' + capabilities.includes('picker-components') + ', panel-editors ' + capabilities.includes('panel-editors');
const grid = (columns: number) => ({ label: seen, family: 'grid', variant: { columns }, render: () => <Spread /> });
export default defineTemplate({ id: 'host', version: '1', contract: 1, requires: ${JSON.stringify(requires)},
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  parameters: { paper: p.string({ label: 'Paper', default: 'white' }), accent: p.string({ label: 'Accent', default: 'red' }) },
  editors: { paper: { label: 'Edit paper', parameters: ['paper'], component: PaperEditor } },
  layoutFamilies: { grid: { label: 'Grid', picker: { label: 'Grid size', component: GridPicker,
    choices: [{ tag: 'columns', label: 'Columns', options: { 2: '2 columns', 3: '3 columns' } }] } } },
  spreads: { g2: grid(2), g3: grid(3) },
});`;

async function open(name: string, requires: string[]) {
  const folder = join(work, name + '.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), template(requires));
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: name,
    template: { id: 'host', version: '1' }, spreads: [{ id: 'one', definition: 'g2' }] }));
  await writeFile(join(folder, 'photos.json'), '{}');
  process.env.IMAGEFLOW_BOOK = folder;
  const backend = await createNodeBackend();
  const statuses: any[] = [];
  await backend.subscribe((channel, payload: any) => { if (channel === 'bookStatus' && payload.type === 'status') statuses.push(payload.status); });
  const current = (await backend.call('currentProject', [])) as { value: any };
  await backend.call('requestBookStatus', [current.value.id]);
  return { backend, book: current.value, status: statuses.at(-1) };
}

test('the native service declares picker components missing to the template, the frames and the Inspector', nightly, async (t) => {
  const { backend, book, status } = await open('Host', ['layout-family-choices']);
  t.after(() => backend.close());
  assert.deepEqual(backend.hostWithout(), ['picker-components']);
  // The template module reads the reduced list in the frame the service loads it in.
  assert.equal(status.state, 'ready', status.message);
  assert.equal(status.template.spreads.g2.label, 'picker-components false, panel-editors true');
  // A render frame builds `capabilities` from its book's data (render.tsx).
  const data = await backend.fetchRender('imageflow://render/render/' + book.id + '/data');
  assert.deepEqual(JSON.parse(data.body.toString()).without, ['picker-components']);
  // The Inspector draws the component picker's axes. `paper` belongs to an editor, so it has no control here, as in the
  // desktop app; the editor is listed for the Inspector to open, although the template marks no node with `paper`.
  const { value: state } = (await backend.call('inspector', [{ op: 'state', sheet: book.sheets.indexOf('one') }])) as { value: any };
  assert.deepEqual(state.familyChoices.map((choice: any) => [choice.tag, choice.options.length]), [['columns', 2]]);
  assert.deepEqual(state.sections.flatMap((section: any) => section.fields.map((field: any) => field.key)), ['accent']);
  assert.deepEqual(state.documentEditors, [{ id: 'paper', label: 'Edit paper' }]);
});

test('a template that requires picker components is refused, and one that requires panel editors loads', nightly, async (t) => {
  const refused = await open('Refused', ['layout-family-choices', 'picker-components']);
  t.after(() => refused.backend.close());
  assert.equal(refused.status.state, 'error');
  const provided = capabilities.filter((name) => name !== 'picker-components').join(', ');
  assert.equal(refused.status.message, 'Template → requires: This template requires controls this app does not draw: ' +
    'picker-components. This app provides: ' + provided + '.');
  const loaded = await open('Editors', ['layout-family-choices', 'panel-editors']);
  t.after(() => loaded.backend.close());
  assert.equal(loaded.status.state, 'ready', loaded.status.message);
});

test('the embedded page reports the list the service hands it', async () => {
  const source = await readFile(join(process.cwd(), 'mac/service/editor-bridge.js'), 'utf8');
  const told = (without?: string[]) => {
    const window: any = { __imageflowHost: { secret: 's', basePath: '/s/s/', without }, addEventListener: () => {} };
    // Enough of a page for the bridge to install `window.imageflow`: its requests never answer and its timers never fire.
    new Function('window', 'document', 'location', 'fetch', 'setInterval', source)(
      window, { readyState: 'complete' }, { search: '', origin: 'http://127.0.0.1' }, () => new Promise(() => {}), () => 0);
    return window.imageflow.hostWithout();
  };
  assert.deepEqual(told(['picker-components']), ['picker-components']);
  assert.deepEqual(told(), []);
});
