import { commandState } from './commands';
import type { BookMenuState, SpreadCommand } from './desktop';
import { Icon } from './Icon';

const buttons = [
  ['add-spread', 'Add', 'add', ''],
  ['duplicate-spread', 'Duplicate', 'duplicate', ''],
  ['move-spread-up', 'Move spread up', 'up', ' (⌥⌘↑)'],
  ['move-spread-down', 'Move spread down', 'down', ' (⌥⌘↓)'],
  ['delete-spread', 'Delete', 'delete', ''],
] as const;

export function SpreadBar({ state, run }: { state: BookMenuState; run: (command: SpreadCommand) => void }) {
  return <div className="spread-bar">
    <span className="eyebrow">Spreads</span>
    <div className="icon-actions">
      {buttons.map(([id, name, icon, shortcut]) => {
        const { label, enabled } = commandState(id, state);
        return <button key={id} aria-label={name} title={label + shortcut} disabled={!enabled} onClick={() => run(id)}><Icon name={icon} /></button>;
      })}
    </div>
  </div>;
}
