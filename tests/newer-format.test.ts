import assert from 'node:assert/strict';
import test from 'node:test';
import { newerBookMessage, setNativeAppRuns } from '../src/newer-format';
import { runsNativeApp } from '../scripts/update-feed';

// What ImageFlow 1.1 says of a book that 1.2 saved or synced (issue 802). 1.1 is the last release for macOS 13 and 14
// (and was published for Apple silicon alone), so "Update ImageFlow" is right only where 1.2 runs. These are the texts a user reads; a change
// to one of them is a change to the bridge, which cannot be reworded on a Mac once it is the last release there.
const needs = 'which needs macOS 15 or later on a Mac with Apple silicon';

test('the Macs that are pointed to the update are the ones the hand-over reaches', () => {
  // `runsNativeApp` is the rule of the hand-over, which 1.1 asked of its own platform and macOS.
  for (const [platform, system, runs] of [['darwin-arm64', '15.0', true], ['darwin-arm64', '26.1', true], ['darwin-arm64', '14.7.2', false],
    ['darwin-arm64', '13.6', false], ['darwin-x64', '15.3', false], ['darwin-x64', '13.0', false]] as const) {
    assert.equal(runsNativeApp(platform, system), runs, platform + ' on macOS ' + system);
  }
});
