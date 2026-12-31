import assert from 'node:assert/strict';
import test from 'node:test';
import { capabilities, capabilitiesFor, hostSurfaces, surfacesWithoutFrames } from '../src/runtime-exports';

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
