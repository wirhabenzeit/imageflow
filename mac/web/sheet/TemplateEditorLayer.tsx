// The editor of an element or of the document on the page: the shared ElementEditorDialog, which keeps the template's code
// in its frame. In place of what it edits its bar is the app's (editBar.ts); as a dialog it is all here.
import { ElementEditorDialog } from '../../../src/ElementEditor';
import type { TemplateEditor } from './useTemplateEditor';
import type { SheetView } from './view';

export function TemplateEditorLayer({ view, templateEditor, shown, stage, bars }: {
  view: SheetView; templateEditor: TemplateEditor; shown: NonNullable<TemplateEditor['shown']>; stage: HTMLElement | null; bars: HTMLElement | null;
}) {
  const { editor, summary, sheet, template, placement } = shown;
  return <ElementEditorDialog project={summary.id} book={summary.project} template={template} spread={sheet} params={summary.project.params}
    target={editor} presentation={editor.presentation} placement={placement} click={editor.click} stage={stage} host={bars}
    shown={templateEditor.setShowing} finishRef={templateEditor.finishRef} canvasReady={view.interactive} geometry={view.geometry}
    edit={(_change, label, operations) => templateEditor.save(operations, label)} close={templateEditor.close} network={summary.network?.join(' ')} />;
}
