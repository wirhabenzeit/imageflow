// Draws an edit bar from its description (ADR 0017, `edit-bar.ts`): the crop toolbar, the text bar, the element bar and
// the Markdown box's bar. Every control a description holds is drawn here, with the app's own controls; what it does is
// sent back as an `EditBarAction` through `onAction`. The host keeps the bar's container (where it sits, its events) and
// the surfaces the description does not hold: `panels` by the id of the item or menu option that opens one, `surfaces`
// by the id of the group they are drawn before.

import { Fragment, useEffect, useRef } from 'react';
import type { ComponentPropsWithRef, MouseEvent, ReactNode, PointerEvent as ReactPointerEvent } from 'react';
import { ActionMenu, Submenu } from './ActionMenu';
import { editBarSignature } from './edit-bar';
import type { EditBar as Bar, EditBarAction, EditBarEntry, EditBarGroup, EditBarItem, EditBarLabel, EditBarOption, EditBarParameter, EditBarShortcut } from './edit-bar';
import { DoneButton, OverflowFlyout } from './EditingBar';
import { CompactListsContext, Field } from './Fields';
import { Icon } from './Icon';
import { Slider } from './Slider';

// Revisions are counted over all bars: a box or field of the same name opened later never has a closed bar's revision.
let revisions = 0;

/**
 * The bar with the revision it has now: a new one when its items, their targets, its menus' options or what is enabled
 * change (`editBarSignature`). Builders are given revision 0.
 */
export function useBarRevision(bar: Bar): Bar {
  const last = useRef({ signature: '', revision: 0 });
  const signature = editBarSignature(bar);
  if (signature !== last.current.signature) last.current = { signature, revision: ++revisions };
  return { ...bar, revision: last.current.revision };
}

/** What the native Mac app installs to draw the bars itself (mac/service/live-editor.mjs). `run` does one of a bar's actions. */
export type EditBarHost = { publish(kind: string, state: object, run: (name: string, payload: Record<string, unknown>) => boolean): void; retract(kind: string, run: unknown): void };
export const editBarHost = () => (window as unknown as { __imageflowEditBar?: EditBarHost }).__imageflowEditBar;

/**
 * Hands an element's or a popover's bar to the native app, which draws it from its description. In the standalone app nothing listens. The app
 * sends `item` with the action's item, revision and value as JSON; `done` is of whatever the bar is by then, after what was entered just before
 * it. `cancel` is Escape in one of the app's own fields.
 */
export function useNativeBar(bar: Bar | undefined, onAction: (action: EditBarAction) => void, cancel: () => void) {
  const latest = useRef({ bar, onAction, cancel });
  latest.current = { bar, onAction, cancel };
  const described = bar && JSON.stringify(bar), kind = bar?.owner.kind, label = bar?.label;
  useEffect(() => {
    const host = editBarHost();
    if (!host || !described || !kind) return;
    const run = (name: string, payload: Record<string, unknown>) => {
      const { bar, onAction, cancel } = latest.current;
      if (!bar) return false;
      if (name === 'item') onAction({ owner: bar.owner, revision: Number(payload.revision), itemId: String(payload.itemId),
        ...(typeof payload.value === 'string' ? { value: JSON.parse(payload.value) as unknown } : {}) });
      else if (name === 'done') onAction({ owner: bar.owner, revision: bar.revision, itemId: 'done' });
      else if (name === 'cancel') cancel();
      else return false;
      return true;
    };
    host.publish(kind, { kind, label, bar: described }, run);
    return () => host.retract(kind, run);
  }, [described, kind, label]);
}

// The letters of the text marks' buttons, by their icon.
const marks: Record<string, string> = { bold: 'B', italic: 'I', strike: 'S' };
const keysOf = (shortcut?: EditBarShortcut) => shortcut && [...shortcut.modifiers ?? [], shortcut.key].join('+');
// Keeps the focus and selection where they are while a mark's button is pressed.
const keepSelection = (event: ReactPointerEvent | MouseEvent) => event.preventDefault();
export const parametersOf = (items: readonly EditBarItem[]): EditBarParameter[] => items.flatMap((item) =>
  item.kind === 'parameter' ? [item] : item.kind === 'group' || item.kind === 'flyout' ? parametersOf(item.items) : []);
const choicesOf = (options: readonly EditBarOption[]): EditBarOption[] => options.flatMap((option) => [option, ...option.options ?? []]);

/**
 * A menu of a bar, also where a panel shows one of its own (the docked popover's text source). The text source menu names
 * what the box shows; any other menu is the three dots, with the panels its options open beside them.
 */
export function drawMenu(item: Extract<EditBarItem, { kind: 'menu' }>, choose: (option: string) => void, panels: Partial<Record<string, ReactNode>> = {}) {
  const options = (choices: readonly EditBarOption[]): ReactNode => choices.map((option) => <Fragment key={option.id}>
    {option.separatorBefore && <hr />}
    {option.options
      ? <Submenu label={option.label} disabled={!option.enabled}>{options(option.options)}</Submenu>
      : <button type="button" disabled={!option.enabled} title={option.hint} aria-keyshortcuts={keysOf(option.shortcut)}
        onClick={() => choose(option.id)}>{option.label}</button>}
  </Fragment>);
  if (item.icon === 'document') return <ActionMenu className="text-source-menu" label={<><Icon name="document" /><span title={item.hint}>{item.label}</span>
    {item.detail && <small>{item.detail}</small>}<Icon name="chevron" /></>}>{options(item.options)}</ActionMenu>;
  return <div className="crop-actions">
    <ActionMenu className="crop-more" label={<><Icon name="more" size={16} /><span className="visually-hidden">{item.label}</span></>}>
      {options(item.options)}
    </ActionMenu>
    {choicesOf(item.options).map(({ id }) => panels[id]).find(Boolean)}
  </div>;
}

type Props = Omit<ComponentPropsWithRef<'div'>, 'role' | 'title' | 'aria-label' | 'children'> & {
  bar: Bar;
  onAction: (action: EditBarAction) => void;
  panels?: Partial<Record<string, ReactNode>>;
  surfaces?: Partial<Record<string, ReactNode>>;
  // Draws a parameter in place of the plain field, for a host that holds what is typed: `change` sends its new value, and
  // `note` is the line of text after it.
  parameter?: (item: EditBarParameter, change: (value: unknown) => void, note?: EditBarLabel) => ReactNode;
  // Whether a value is being typed in one of these entries of More settings (OverflowFlyout).
  typing?: (items: readonly EditBarEntry[]) => boolean;
};

export function EditBar({ bar, onAction, panels = {}, surfaces = {}, parameter, typing, ...container }: Props) {
  const send = (itemId: string, value?: unknown, phase?: EditBarAction['phase']) =>
    onAction({ owner: bar.owner, revision: bar.revision, itemId, ...(value === undefined ? {} : { value }), ...(phase ? { phase } : {}) });

  function field(item: EditBarParameter) {
    const { field: node, presentation, oneLine } = item;
    const control = <Field compact={presentation === 'inline'} param={node.label === node.param.label ? node.param : { ...node.param, label: node.label }}
      value={node.value} description={oneLine ? undefined : node.description} change={(value) => send(item.id, value)} />;
    // In a one-line place a list is a button that opens it.
    return oneLine ? <CompactListsContext.Provider value={true}>{control}</CompactListsContext.Provider> : control;
  }

  function label(item: EditBarLabel) {
    if (item.tone === 'title') return <strong className={bar.owner.kind === 'element' ? 'inline-editor-title' : undefined}>{item.label}</strong>;
    if (item.id === 'status') return <p className={'inline-editor-status' + (item.tone === 'error' ? ' error-text' : '')}
      role={item.tone === 'error' ? 'alert' : 'status'} title={item.hint}>{item.label}</p>;
    if (item.id === 'zoom-value') return <span className="crop-zoom">{item.label}</span>;
    if (item.id === 'ppi') return <span className={'crop-ppi' + (item.tone === 'error' ? ' low' : item.tone === 'warning' ? ' fair' : '')} title={item.hint}>{item.label}</span>;
    if (item.id === 'elsewhere') return <span className="inline-caption-elsewhere" title={item.hint}>{item.label}</span>;
    return <small className="field-description">{item.label}</small>;
  }

  function command(item: Exclude<EditBarItem, EditBarParameter | EditBarLabel | Extract<EditBarItem, { kind: 'group' }>>) {
    switch (item.kind) {
      case 'button':
        if (item.primary) return <DoneButton shortcut={item.shortcut?.modifiers?.includes('meta') ? '⌘↩' : '↩'} disabled={!item.enabled} done={() => send(item.id)} />;
        if (item.icon && marks[item.icon]) return <button type="button" className={'format-' + item.icon} title={item.hint} aria-label={item.hint} disabled={!item.enabled}
          onPointerDown={keepSelection} onMouseDown={keepSelection} onClick={() => send(item.id)}>{marks[item.icon]}</button>;
        if (item.icon) return <button type="button" aria-label={item.label} title={item.hint} disabled={!item.enabled} onClick={() => send(item.id)}>
          <Icon name={item.icon as 'minus' | 'plus'} /></button>;
        return <button type="button" title={item.hint} disabled={!item.enabled} onClick={() => send(item.id)}>{item.label}</button>;
      case 'toggle':
        // One that opens a panel of the host's holds the panel beside it.
        return item.opens ? <div className="crop-actions">
          <button type="button" aria-expanded={item.active} title={item.hint} disabled={!item.enabled} onClick={() => send(item.id)}>{item.label}</button>
          {panels[item.id]}
        </div> : <button type="button" aria-pressed={item.active} title={item.hint} disabled={!item.enabled} onClick={() => send(item.id)}>{item.label}</button>;
      case 'slider':
        return <Slider aria-label={item.label} min={item.min} max={item.max} step={item.step} value={item.value} disabled={!item.enabled || undefined}
          onChange={(event) => send(item.id, event.target.valueAsNumber, 'change')} onPointerUp={() => send(item.id, undefined, 'commit')} />;
      case 'menu':
        return drawMenu(item, (option) => send(item.id, option), panels);
      case 'flyout':
        return <OverflowFlyout label={item.label} typing={typing && (() => typing(item.items))}>{draw(item.items)}</OverflowFlyout>;
    }
  }

  function draw(items: readonly EditBarItem[]): ReactNode {
    return items.map((item, index) => {
      if (item.kind === 'group') return <fieldset key={item.id} className="control-group">
        <legend>{item.label}</legend>
        {item.description && <p className="control-description">{item.description}</p>}
        {draw(item.items)}
      </fieldset>;
      if (item.kind === 'parameter') {
        const next = items[index + 1];
        const note = next?.kind === 'label' && next.id.startsWith('note:') ? next : undefined;
        return <Fragment key={item.id}>{parameter ? parameter(item, (value) => send(item.id, value), note) : field(item)}</Fragment>;
      }
      // A host that draws its parameters draws the line after one with it.
      if (item.kind === 'label') return parameter && item.id.startsWith('note:') ? null : <Fragment key={item.id}>{label(item)}</Fragment>;
      return <Fragment key={item.id}>{command(item)}</Fragment>;
    });
  }

  function group({ id, items }: EditBarGroup) {
    const content = draw(items);
    if (id === 'photo') return <div className="crop-params">{content}</div>;
    if (id.startsWith('settings:')) return <div className="crop-params"><div className="compact-fields">{content}</div></div>;
    if (id === 'format') return <span className="inline-text-format" role="group" aria-label="Formatting">{content}</span>;
    if (id === 'fields') return <fieldset className="crop-params inline-editor-fields" disabled={parametersOf(items).every(({ enabled }) => !enabled)}>{content}</fieldset>;
    // The element bar's More settings, off with its fields; outside their one-line styles.
    if (id === 'more') return <fieldset className="inline-editor-more" disabled={parametersOf(items).every(({ enabled }) => !enabled)}>{content}</fieldset>;
    if (id === 'actions' && bar.owner.kind === 'popover') return <div className="ep-actions">{content}</div>;
    return content;
  }

  // A popover's own part and settings share one row, which is off as a whole while editing is paused (`hint` says why).
  const inRow = ({ id }: EditBarGroup) => bar.owner.kind === 'popover' && (id === 'content' || id === 'settings');
  return <div {...container} role="toolbar" aria-label={bar.label} title={bar.hint}>
    {bar.owner.kind === 'popover' && <fieldset className="ep-compact-row" disabled={!!bar.hint}>
      {bar.groups.filter(inRow).map((held) => <Fragment key={held.id}>{surfaces[held.id]}{draw(held.items)}</Fragment>)}
    </fieldset>}
    {bar.groups.filter((held) => !inRow(held)).map((held) => <Fragment key={held.id}>{surfaces[held.id]}{group(held)}</Fragment>)}
  </div>;
}
