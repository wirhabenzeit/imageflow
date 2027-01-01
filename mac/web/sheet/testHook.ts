// What the checks of the native app (mac/checks) read of the page and ask of it, on `window.__imageflowSheetTest`: the
// book as the app serves it to the page and as the page shows it with the changes since, and to open the editor of a box or field as the app's Inspector does, or one by its name. `editing` is what the user edits, as the app is told. Nothing in the
// product uses it, and the page of a release build does not have it (`__IMAGEFLOW_TEST_HOOK__`). The open editor's state is at `window.__imageflowEditBar` (editBar.ts).
import type { ProjectSummary } from '../../../src/book-summary';
import type { SheetHost } from './host';
import type { EditorRequest } from './lifecycle';
import type { PageAsks } from '../../../src/page-protocol';

declare global {
  /** Set by mac/web/build.mjs: false for a release, whose bundle then has nothing of this file. */
  const __IMAGEFLOW_TEST_HOOK__: boolean;
}

export type SheetTestHook = {
  book(): Promise<ProjectSummary | undefined>;
  shown(): ProjectSummary | undefined;
  select(owner: PageAsks['selectOwner']['params']): Promise<PageAsks['selectOwner']['result']>;
  openEditor(request: EditorRequest): Promise<{ opened: boolean }>;
  editing(): string;
  /** What the frame of the sheet asks for a state of the book with, for a check to count how often it does. */
  host: Pick<SheetHost, 'renderData'>;
};
export const installTestHook = (hook: SheetTestHook) => {
  (window as unknown as { __imageflowSheetTest: SheetTestHook }).__imageflowSheetTest = hook;
};
