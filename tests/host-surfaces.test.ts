import assert from 'node:assert/strict';
import test from 'node:test';
import { hostWithout, setHostWithout, withoutArgument, withoutArguments } from '../desktop/host-surfaces';
import { renderData } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import { drawsAxes } from '../src/layouts';
import { capabilities, capabilitiesFor, hostSurfaces, surfacesIn, surfacesWithoutFrames } from '../src/runtime-exports';

// The test run without template frames (`IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, ADR 0016): the main process reads the switch, tells
// each window and each render frame which surfaces the host lacks, and a template's `capabilities` omit them.

test('the switch is on for 1 only, and then the host lacks both panel surfaces', () => {
  assert.deepEqual(surfacesWithoutFrames('1'), ['picker-components', 'panel-editors']);
  for (const value of [undefined, '', '0', 'true', 'panel-editors']) assert.deepEqual(surfacesWithoutFrames(value), [], String(value));
  // A copy: the list of the surfaces is not changed by whoever holds the result.
  surfacesWithoutFrames('1').pop();
  assert.deepEqual(hostSurfaces, ['picker-components', 'panel-editors']);
});

test('the capabilities under the switch omit exactly the two surface names, and the others stay in their order', () => {
  const under = capabilitiesFor({ without: surfacesWithoutFrames('1') });
  assert.equal(under.includes('picker-components') || under.includes('panel-editors'), false);
  assert.deepEqual(under, capabilities.filter((name) => name !== 'picker-components' && name !== 'panel-editors'));
  // `layout-family-choices` stays, so a template's run-time test finds a host that knows the surface names and lacks them.
  assert.equal(under.includes('layout-family-choices'), true);
  assert.deepEqual(capabilitiesFor({ without: surfacesWithoutFrames(undefined) }), capabilities);
});

test('a window is told the surfaces its host lacks as a start-up argument, and reads back only the names it knows', () => {
  setHostWithout([]);
  assert.deepEqual(withoutArguments(), []);
  setHostWithout(surfacesWithoutFrames('1'));
  const [argument] = withoutArguments();
  assert.equal(argument, withoutArgument + 'picker-components,panel-editors');
  assert.deepEqual(surfacesIn(argument.slice(withoutArgument.length)), ['picker-components', 'panel-editors']);
  assert.deepEqual(surfacesIn('panel-editors,unknown'), ['panel-editors']);
  assert.deepEqual(surfacesIn(undefined), []);
  assert.deepEqual(surfacesIn(''), []);
  setHostWithout([]);
  assert.deepEqual(hostWithout(), []);
});

test('a render frame is told the surfaces in its book\'s data, and not when the host has them all', () => {
  const book = {
    folder: '/tmp/Book.imageflow', project: { schemaVersion: 1, title: 'Test', template: { id: 'starter', version: '1.0.0' }, params: {}, spreads: [], texts: {}, files: {} },
    photoIndex: {}, photos: new Map(), texts: {}, files: {}, assets: { files: new Map(), urls: {}, pictureScopes: {} },
    manifests: {}, readOnly: false, cache: '/tmp/cache',
  } as unknown as OpenProject;
  try {
    setHostWithout([]);
    assert.equal('without' in renderData(book, 'x', 'edit'), false);
    setHostWithout(surfacesWithoutFrames('1'));
    assert.deepEqual(renderData(book, 'x', 'edit').without, ['picker-components', 'panel-editors']);
    // Export and checks read the same list: a template sees one host everywhere.
    assert.deepEqual(renderData(book, 'x', 'export').without, ['picker-components', 'panel-editors']);
  } finally { setHostWithout([]); }
});

test('without picker components the axes are drawn whenever there are any, and a component-only picker shows nothing', () => {
  const axes = [{ tag: 'size', label: 'Size', options: { s: 'Small', l: 'Large' } }];
  const family = (picker: object) => ({ label: 'Photo', picker });
  const none: string[] = [];
  const noPickers = ['picker-components'];
  assert.deepEqual([{ choices: axes }, { choice: axes[0] }, { component: true, choices: axes }, { component: true }, {}].map((picker) => drawsAxes(family(picker), none)),
    [true, true, false, false, false], 'the desktop app draws a component over its axes');
  assert.deepEqual([{ choices: axes }, { choice: axes[0] }, { component: true, choices: axes }, { component: true }, {}].map((picker) => drawsAxes(family(picker), noPickers)),
    [true, true, true, false, false], 'a host without picker components draws the axes of a component picker too');
  // The editors' surface does not matter to pickers.
  assert.equal(drawsAxes(family({ component: true, choices: axes }), ['panel-editors']), false);
});
