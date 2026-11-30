/** Whether keyboard focus is in a field that takes typed text, whose Undo and Redo are the system's text ones. */
export const isTextField = (node: Element | null) => !!node?.matches('textarea, [contenteditable="true"], input:not([type="checkbox"]):not([type="radio"]):not([type="range"]):not([type="color"]):not([type="button"]):not([type="file"])');
