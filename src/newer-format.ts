/**
 * What this app says of a book that ImageFlow 1.2 or later saved or synced (issue 802). This app, 1.1, is the last
 * release for macOS 13 and 14 and for Intel Macs: 1.2 is the native app, which needs macOS 15 on Apple silicon, and a
 * book it saved has a book format and a sync format this app does not read. On a Mac that can run 1.2 the answer is to
 * update; on any other Mac there is no update to take, so the texts say that the book stays out of reach here.
 *
 * Whether this Mac can run 1.2 is not found out here: this module has no Node or Electron API. The host says it once
 * when it starts (`setNativeAppRuns`): the main process by `runsNativeApp` (src/update-feed.ts), which also decides the
 * hand-over, and each window by what the main process told it. Until it is said, no update is promised.
 */
let runs = false;
/** Says whether this Mac can run ImageFlow 1.2, the native app. Once, when the process starts. */
export const setNativeAppRuns = (value: boolean) => { runs = value; };
/** Whether an update to ImageFlow 1.2 is this Mac's to take. */
export const nativeAppRuns = () => runs;

const needs = 'macOS 15 or later on a Mac with Apple silicon';

/** Why a book of a later format (`project.json` → `schemaVersion`) is not opened. */
export const newerBookMessage = (version: number) => 'This book was saved by ImageFlow 1.2 or later (book format ' + version + ')' +
  (runs ? '. Update ImageFlow to open it.' : ', which needs ' + needs + '. This Mac can no longer open it.') + ' The book was not changed.';
/**
 * Why a book whose sync records are of a later format (`NewerSyncFormatError`) is not synced. It speaks of sync only: a copy
 * of the book that is on this Mac is of this app's format and still opens, and a book that is only on the remote has the
 * row's own text (`newerOpenHint`).
 */
export const newerSyncMessage = () => 'This book was synced by ImageFlow 1.2 or later' +
  (runs ? '. Update ImageFlow to sync it.' : ', which needs ' + needs + '. This Mac can no longer sync it.') + ' The book was not changed.';
/** Why a sync record of this Mac (its state folder) that a later version wrote is not read. */
export const newerSyncRecordMessage = () => 'This book was synced by ImageFlow 1.2 or later' +
  (runs ? '. Update ImageFlow to open it. If an older copy of ImageFlow opened instead of the current one, quit it and open the current one.'
    : ', which needs ' + needs + '. This Mac can no longer open it.');
/** Why such a book is not renamed in, or removed from, the library: it is the later version's to change. */
export const newerLibraryRefusal = (title: string, verb: 'rename' | 'remove') => '“' + title + '” was synced by ImageFlow 1.2 or later' +
  (runs ? '. Update ImageFlow to ' + verb + ' it.' : ', which needs ' + needs + '. This Mac can no longer ' + verb + ' it.');

/** The state in a few words, for the lists of books: a step to take where there is one, a fact where there is none. */
export const newerStateLabel = () => runs ? 'Needs an update' : 'Needs ImageFlow 1.2';
/** The same in the status bar of the open book, whose label is otherwise what a click does. */
export const newerStatusLabel = () => runs ? 'Update to sync' : 'Needs ImageFlow 1.2';
/** What stands beside the label where nothing can be done: there is no button to explain it. */
export const newerStateDetail = () => runs ? undefined : 'ImageFlow 1.2 or later synced this book. It needs ' + needs + ', so this Mac can no longer sync it.';
/** What the row of a book that is only on the remote says when pointed at. */
export const newerOpenHint = () => runs ? 'Update ImageFlow to open this book.' : 'ImageFlow 1.2 or later synced this book. It needs ' + needs + ', so this Mac can no longer download or open it.';
/** Why Remove from Recents is not offered for such a book. */
export const newerRemoveHint = () => runs ? 'Update ImageFlow to remove this book.' : 'ImageFlow 1.2 or later synced this book. Only that version removes it.';
