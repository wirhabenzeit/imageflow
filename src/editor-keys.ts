// Some input methods send the last key with keyCode 229 after isComposing has cleared.
export function composingKey(event: Pick<KeyboardEvent, 'isComposing' | 'keyCode'>) {
  return event.isComposing || event.keyCode === 229;
}

// Plain Return belongs to a multiline field. The modified shortcut works in either kind of field.
export function appliesOnReturn(event: Pick<KeyboardEvent, 'key' | 'metaKey' | 'ctrlKey'>, multiline: boolean) {
  return event.key === 'Enter' && (!multiline || event.metaKey || event.ctrlKey);
}
