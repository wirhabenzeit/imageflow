import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { PresentationHost, TextHost } from '../src/page-hosts';

// The build checks these types (`tsc --noEmit`): a call that the page's host does not answer is an error, and an `@ts-expect-error` without one is, too.
export const uncallable = (presentation: PresentationHost, text: TextHost) => {
  // @ts-expect-error The page of a presentation changes nothing in the book.
  void presentation.saveProject('book', {});
  // @ts-expect-error Only the page of a presentation has a host in its window, and src/main.tsx hands it on.
  void window.imageflow;
  // @ts-expect-error The View menu sends zoom commands only.
  presentation.onCommand((command: 'undo') => command);
  // @ts-expect-error The canvas has an actual size, a presentation only fits its sheet.
  presentation.onCommand((command: 'zoom-actual') => command);
  // @ts-expect-error A page opens a text of the book, and makes no new one.
  void text.showMarkdown({ name: 'New' });
  // @ts-expect-error Assets are removed in the app's own windows.
  void text.sourceAction({ action: 'remove', key: 'markdown:intro' });
};

test('the page of a presentation has the calls it makes, and Node has no host', () => {
  const host: Record<keyof PresentationHost, true> = { presentationState: true, onProjectChanged: true, onCommand: true, setPresentationSpread: true, closePresentation: true };
  assert.equal(Object.keys(host).length, 5);
  assert.equal(typeof uncallable, 'function');
});
