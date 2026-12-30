import assert from 'node:assert/strict';
import test from 'node:test';
import { nativeAppRuns, newerBookMessage, newerLibraryRefusal, newerOpenHint, newerRemoveHint, newerStateDetail, newerStateLabel, newerStatusLabel, newerSyncMessage,
  newerSyncRecordMessage, setNativeAppRuns } from '../src/newer-format';
import { runsNativeApp } from '../src/update-feed';
import { NewerSyncFormatError } from '../src/sync-snapshot';
import { unsupportedBookMessage } from '../src/project';

// What ImageFlow 1.1 says of a book that 1.2 saved or synced (issue 802). 1.1 is the last release for macOS 13 and 14
// and for Intel Macs, so "Update ImageFlow" is right only where 1.2 runs. These are the texts a user reads; a change
// to one of them is a change to the bridge, which cannot be reworded on a Mac once it is the last release there.
const needs = 'which needs macOS 15 or later on a Mac with Apple silicon';

test('a Mac that cannot run ImageFlow 1.2 is told why the book is out of reach, and never to update', () => {
  assert.equal(nativeAppRuns(), false, 'no update is promised before the host has said that there is one');
  assert.equal(newerBookMessage(8), 'This book was saved by ImageFlow 1.2 or later (book format 8), ' + needs + '. This Mac can no longer open it. The book was not changed.');
  assert.equal(unsupportedBookMessage({ schemaVersion: 8 }), newerBookMessage(8));
  assert.equal(newerSyncMessage(), 'This book was synced by ImageFlow 1.2 or later, ' + needs + '. This Mac can no longer sync it. The book was not changed.');
  assert.equal(new NewerSyncFormatError().message, newerSyncMessage());
  assert.equal(newerSyncRecordMessage(), 'This book was synced by ImageFlow 1.2 or later, ' + needs + '. This Mac can no longer open it.');
  assert.equal(newerLibraryRefusal('Trip', 'rename'), '“Trip” was synced by ImageFlow 1.2 or later, ' + needs + '. This Mac can no longer rename it.');
  assert.equal(newerLibraryRefusal('Trip', 'remove'), '“Trip” was synced by ImageFlow 1.2 or later, ' + needs + '. This Mac can no longer remove it.');
  assert.equal(newerStateLabel(), 'Needs ImageFlow 1.2');
  assert.equal(newerStatusLabel(), 'Needs ImageFlow 1.2');
  assert.equal(newerStateDetail(), 'ImageFlow 1.2 or later synced this book. It needs macOS 15 or later on a Mac with Apple silicon, so this Mac can no longer sync it.');
  assert.equal(newerOpenHint(), 'ImageFlow 1.2 or later synced this book. It needs macOS 15 or later on a Mac with Apple silicon, so this Mac can no longer download or open it.');
  for (const text of [newerBookMessage(8), newerSyncMessage(), newerSyncRecordMessage(), newerLibraryRefusal('Trip', 'remove'), newerStateLabel(), newerStatusLabel(), newerStateDetail()!, newerOpenHint(), newerRemoveHint()]) {
    assert.doesNotMatch(text, /update/i);
  }
});

test('a Mac that can run ImageFlow 1.2 is pointed to the update', (t) => {
  setNativeAppRuns(true);
  t.after(() => setNativeAppRuns(false));
  assert.equal(newerBookMessage(8), 'This book was saved by ImageFlow 1.2 or later (book format 8). Update ImageFlow to open it. The book was not changed.');
  assert.equal(newerSyncMessage(), 'This book was synced by ImageFlow 1.2 or later. Update ImageFlow to sync it. The book was not changed.');
  assert.equal(new NewerSyncFormatError().message, newerSyncMessage());
  assert.equal(newerSyncRecordMessage(), 'This book was synced by ImageFlow 1.2 or later. Update ImageFlow to open it. If an older copy of ImageFlow opened instead of the current one, quit it and open the current one.');
  assert.equal(newerLibraryRefusal('Trip', 'rename'), '“Trip” was synced by ImageFlow 1.2 or later. Update ImageFlow to rename it.');
  assert.equal(newerStateLabel(), 'Needs an update');
  assert.equal(newerStatusLabel(), 'Update to sync');
  assert.equal(newerStateDetail(), undefined);
  assert.equal(newerOpenHint(), 'Update ImageFlow to open this book.');
  assert.equal(newerRemoveHint(), 'Update ImageFlow to remove this book.');
});

test('the Macs that are pointed to the update are the ones the hand-over reaches', () => {
  // The main process says `runsNativeApp` of its own platform and macOS (desktop/main.ts): the rule of the hand-over.
  for (const [platform, system, runs] of [['darwin-arm64', '15.0', true], ['darwin-arm64', '26.1', true], ['darwin-arm64', '14.7.2', false],
    ['darwin-arm64', '13.6', false], ['darwin-x64', '15.3', false], ['darwin-x64', '13.0', false]] as const) {
    assert.equal(runsNativeApp(platform, system), runs, platform + ' on macOS ' + system);
  }
});
