// What the checks of the native app (mac/checks) read of the page and ask of it, on `window.__imageflowSheetTest`: the
// book as the app serves it to the page and as the page shows it with the changes since, and to open the editor of a box or field as the app's Inspector does. Nothing in the
// product uses it. The open editor's state is at `window.__imageflowEditBar` (editBar.ts).
import type { ProjectSummary } from '../../../src/desktop';
import type { PageAsks } from '../../../src/page-protocol';

export type SheetTestHook = {
  book(): Promise<ProjectSummary | undefined>;
  shown(): ProjectSummary | undefined;
  select(owner: PageAsks['selectOwner']['params']): Promise<PageAsks['selectOwner']['result']>;
};
export const installTestHook = (hook: SheetTestHook) => {
  (window as unknown as { __imageflowSheetTest: SheetTestHook }).__imageflowSheetTest = hook;
};
