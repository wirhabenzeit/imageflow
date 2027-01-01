// The keys of the sheet while the canvas has them and no editor is open, which would take them itself. The page says which key it was, where the focus is not in a
// field; what it does is the app's (`canvasKey` of src/page-protocol.ts): the arrows step to the next page or sheet, Delete removes the open spread and ⇧W shows
// the book in its presentation.
import { useEffect, useEffectEvent } from 'react';
import type { KeyboardEvent as ReactKeyboardEvent } from 'react';
import { composingKey } from '../../../src/editor-keys';
import type { AppAsks } from '../../../src/page-protocol';
import type { SheetHost } from './host';

const arrows: Partial<Record<string, AppAsks['canvasKey']['params']['key']>> = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
type Pressed = Pick<KeyboardEvent, 'key' | 'code' | 'repeat' | 'metaKey' | 'ctrlKey' | 'altKey' | 'shiftKey'>;

/** The key of the canvas that was pressed. */
export function canvasKey({ key, code, repeat, metaKey, ctrlKey, altKey, shiftKey }: Pressed): AppAsks['canvasKey']['params']['key'] | undefined {
  if (metaKey || ctrlKey) return undefined;
  if (shiftKey) return code === 'KeyW' ? altKey ? 'present-from-start' : 'present' : undefined;
  if (altKey) return undefined;
  // A key held down removes no more than it was pressed for.
  return key === 'Backspace' || key === 'Delete' ? repeat ? undefined : 'delete' : arrows[key];
}

export function useSheetKeys(host: SheetHost, spread: string | undefined, { isEditing, menu }: { isEditing: boolean; menu: () => void }) {
  const send = (event: KeyboardEvent, except: string) => {
    if (event.defaultPrevented || !spread || isEditing || composingKey(event)) return;
    if (event.target instanceof Element && event.target.closest(except)) return;
    const key = canvasKey(event);
    if (!key) return;
    event.preventDefault();
    host.hostWindow.canvasKey(key, spread);
  };
  // The presentation's keys are the window's, wherever its focus is.
  const present = useEffectEvent((event: KeyboardEvent) => { if (event.shiftKey) send(event, 'input, textarea, select, button, [contenteditable], iframe, dialog'); });
  useEffect(() => {
    window.addEventListener('keydown', present);
    return () => window.removeEventListener('keydown', present);
  }, []);
  return (event: ReactKeyboardEvent<HTMLElement>) => {
    if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); menu(); return; }
    if (!event.shiftKey) send(event.nativeEvent, 'input, textarea, select, button, [contenteditable], dialog');
  };
}
