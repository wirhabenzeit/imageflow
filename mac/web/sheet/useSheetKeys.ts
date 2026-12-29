// The keys of the sheet while the canvas has them: the arrows step to the next page or sheet, Delete removes the open
// spread, the menu key opens its menu, and ⇧W shows the book in its presentation. An open editor takes the keys itself.
import { useEffect, useEffectEvent } from 'react';
import type { KeyboardEvent as ReactKeyboardEvent } from 'react';
import { commandState } from '../../../src/commands';
import type { SpreadCommand } from '../../../src/desktop';
import { composingKey } from '../../../src/editor-keys';
import { coverInstance } from '../../../src/project';
import { sheetOf } from './facts';
import type { SheetHost } from './host';
import { sheetMenuState } from './sheetMenu';
import type { SheetView } from './view';

const arrows: Partial<Record<string, 'up' | 'down' | 'left' | 'right'>> = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };

export function useSheetKeys(host: SheetHost, { facts, template, spread }: SheetView, { isEditing, menu }: { isEditing: boolean; menu: () => void }) {
  const book = facts.summary;
  // One of the window's own commands for the spread, as the Book menu has it; the window carries it out.
  const runSpread = (command: SpreadCommand) => {
    const sheet = sheetOf(facts, spread);
    if (!book || !template || !sheet || !spread || isEditing) return false;
    const state = sheetMenuState({ spreads: book.project.spreads, template, sequence: facts.sequence }, sheet, true, spread === coverInstance);
    if (!commandState(command, state).enabled) return false;
    void host.spreadCommand(command, spread);
    return true;
  };

  // Left and right follow pages, up and down sheets: the app, which decides which sheet is shown, steps.
  const arrowKeys = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (event.defaultPrevented || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey || !spread || isEditing) return;
    if ((event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable], dialog')) return;
    const key = arrows[event.key];
    if (key) { event.preventDefault(); host.hostWindow.arrowKey(key); }
  };
  const canvasKeys = (event: ReactKeyboardEvent<HTMLElement>) => {
    // The window's commands for a spread are not the cover's; its arrows step off it.
    if (spread === coverInstance) return arrowKeys(event);
    if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); menu(); return; }
    // Delete removes the open spread, as the Book menu's item does. A key held down removes no more than it was pressed for.
    if (['Backspace', 'Delete'].includes(event.key) && !event.repeat && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && !event.defaultPrevented) {
      const target = event.target as HTMLElement;
      if (!target.closest('input, textarea, select, [contenteditable]') && target.closest('.canvas') &&
          !composingKey(event.nativeEvent) && runSpread('delete-spread')) event.preventDefault();
    }
    arrowKeys(event);
  };

  // ⇧W shows the book in its presentation, from the cover when the book has one and it is the sheet shown; with ⌥
  // from the beginning, as the View menu's two items are.
  const present = useEffectEvent((event: globalThis.KeyboardEvent) => {
    if (event.defaultPrevented || !event.shiftKey || event.code !== 'KeyW' || event.metaKey || event.ctrlKey) return;
    if (event.target instanceof Element && event.target.closest('input, textarea, select, button, [contenteditable], iframe, dialog')) return;
    const cover = !!facts.coverGeometry;
    const from = cover && (event.altKey || spread === coverInstance) ? coverInstance
      : event.altKey ? book?.project.spreads[0]?.id ?? '' : spread;
    if (!book || !from || isEditing) return;
    event.preventDefault();
    void host.channel.request('startPresentation', { spread: from })
      .then(({ ok }) => { if (!ok) host.hostWindow.notice('The book cannot be presented now.', true); })
      .catch(() => host.hostWindow.notice('The book cannot be presented now.', true));
  });
  useEffect(() => {
    window.addEventListener('keydown', present);
    return () => window.removeEventListener('keydown', present);
  }, []);
  return canvasKeys;
}
