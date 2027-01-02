// Some input methods send the last key with keyCode 229 after isComposing has cleared.
export function composingKey(event: Pick<KeyboardEvent, 'isComposing' | 'keyCode'>) {
  return event.isComposing || event.keyCode === 229;
}

// Plain Return belongs to a multiline field. The modified shortcut works in either kind of field.
export function appliesOnReturn(event: Pick<KeyboardEvent, 'key' | 'metaKey' | 'ctrlKey'>, multiline: boolean) {
  return event.key === 'Enter' && (!multiline || event.metaKey || event.ctrlKey);
}

/**
 * Resolves when the keys typed before now have arrived (#590). A key goes to the frame it is for by a way of its own, which the message that asks for the text can overtake: whoever types
 * and at once chooses another sheet would lose the last letters. Keys on their way are waited for, for a quarter of a second at most.
 */
export async function keysArrived(
  waiting: () => boolean = () => (navigator as { scheduling?: { isInputPending?(): boolean } }).scheduling?.isInputPending?.() ?? false,
  turn: () => Promise<void> = () => new Promise((resolve) => { setTimeout(resolve, 10); }),
) {
  let quiet = 0;
  for (let turns = 0; turns < 25 && quiet < 2; turns++) {
    await turn();
    quiet = waiting() ? 0 : quiet + 1;
  }
}
