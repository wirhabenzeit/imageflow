/**
 * What this app says of a book that ImageFlow 1.2 or later saved or synced (issue 802). This app, 1.1, is the last
 * release for macOS 13 and 14: 1.2 is the native app, which needs macOS 15 on Apple silicon, and a book it saved has a
 * book format and a sync format this app does not read. No release was published for Intel Macs, but 1.1 could be built
 * for one, so the texts name the processor too. On a Mac that can run 1.2 the answer is to
 * update; on any other Mac there is no update to take, so the texts say that the book stays out of reach here.
 *
 * Whether this Mac can run 1.2 is not found out here: this module has no Node or Electron API. The host says it once
 * when it starts (`setNativeAppRuns`): the main process by `runsNativeApp` (scripts/update-feed.ts), which also decides the
 * hand-over, and each window by what the main process told it. Until it is said, no update is promised.
 */
let runs = false;
/** Says whether this Mac can run ImageFlow 1.2, the native app. Once, when the process starts. */
export const setNativeAppRuns = (value: boolean) => { runs = value; };

const needs = 'macOS 15 or later on a Mac with Apple silicon';

/** Why a book of a later format (`project.json` → `schemaVersion`) is not opened. */
export const newerBookMessage = (version: number) => 'This book was saved by ImageFlow 1.2 or later (book format ' + version + ')' +
  (runs ? '. Update ImageFlow to open it.' : ', which needs ' + needs + '. This Mac can no longer open it.') + ' The book was not changed.';
