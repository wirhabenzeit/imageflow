import { dialog } from 'electron';
import type { BrowserWindow } from 'electron';
import { hidden } from './background-mode';
import { macHeader } from './mac-header';

/** `note` explains the options together, under the last of them; an option's own note stays under that option. */
export type SavePanelOptions = { title: string; buttonLabel: string; defaultPath: string; filter: { name: string; extension: string }; note?: string };
/** An option a save panel asks: a pop-up of choices, or a checkbox. The note explains it in smaller text. */
export type SavePanelControl<T> = { label: string; value: T; note?: string } &
  ([T] extends [boolean] ? { choices?: undefined } : { choices: { label: string; value: T }[] });
type Controls<V extends readonly (boolean | number)[]> = { [K in keyof V]: SavePanelControl<V[K]> };

/**
 * A save sheet with options in it (#274, F-061), or undefined when cancelled, with each option's value in order.
 * Electron's save dialog cannot show them, so this runs the panel of the native module. Hidden mode has no panel: it
 * goes through `dialog.showSaveDialog`, which tests replace, with the options among its own as `controls`, and the first
 * also as `control`. A test answers with `values`, or with `value` for the first; an option it leaves out keeps its value.
 */
export async function showSavePanel<V extends readonly (boolean | number)[]>(owner: BrowserWindow, options: SavePanelOptions,
  ...controls: Controls<V>): Promise<{ filePath: string; values: V } | undefined> {
  const { title, buttonLabel, defaultPath, filter, note } = options;
  const list = controls as readonly SavePanelControl<boolean | number>[];
  if (hidden || process.platform !== 'darwin') {
    const answer: { canceled: boolean; filePath?: string; value?: boolean | number; values?: (boolean | number)[] } = await dialog.showSaveDialog(owner, { title, buttonLabel, defaultPath,
      filters: [{ name: filter.name, extensions: [filter.extension] }], ...{ control: list[0], controls: list, note } });
    if (answer.canceled || !answer.filePath) return undefined;
    const given = answer.values ?? (answer.value === undefined ? [] : [answer.value]);
    return { filePath: answer.filePath, values: list.map((control, index) => given[index] ?? control.value) as unknown as V };
  }
  const answer = await macHeader().savePanel(owner.getNativeWindowHandle(), { defaultPath, extension: filter.extension, buttonLabel, note,
    controls: list.map((control) => ({ label: control.label, note: control.note, options: control.choices?.map(({ label }) => label),
      value: control.choices ? control.choices.findIndex(({ value }) => value === control.value) : Number(control.value) })) });
  if (!answer) return undefined;
  return { filePath: answer.filePath, values: list.map((control, index) =>
    control.choices ? control.choices[answer.values[index]].value : !!answer.values[index]) as unknown as V };
}
