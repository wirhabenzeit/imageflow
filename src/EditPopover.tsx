import { adjustsInspector } from './panels';
import { appliesOnReturn, composingKey } from './editor-keys';
import { compactParameter } from './compact-controls';
import { CloseButton, DiscardPrompt, DoneButton } from './EditingBar';
import { createPortal } from 'react-dom';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { KeyboardEvent, ReactNode } from 'react';
import type { TemplateInfo } from './desktop';
import { readEdit, resolveEditPath, writeEdit } from './editing';
import type { EditTarget } from './editing';
import type { Edit } from './Inspector';
import { CompactRow, Field, ParamControl } from './Fields';
import { isParameterValue, resolveParams, sameValue } from './parameters';
import { scopeSpread } from './project';
import { boxDeclaration } from './photo-sets';
import type { PageSide, Project, SpreadState, Values } from './project';
import { controlLayout } from './controls';
import type { ControlNode } from './controls';

type Value = Values[string];
const scopeLabel = { spread: '', document: 'Book', element: '', box: '' } as const;

type Shown =
  | { kind: 'field'; target: EditTarget; label: string; description?: string }
  | { kind: 'group'; label: string; description?: string; children: Shown[] };
const shownFields = (items: Shown[]): Extract<Shown, { kind: 'field' }>[] =>
  items.flatMap((item) => item.kind === 'field' ? [item] : shownFields(item.children));

// Orders the targets for display. A box's or element's own parameters follow its `controls` (order, groups, labels,
// conditions on the current values); parameters it leaves out are not shown. Other marked parameters, such as a
// spread heading on a ctx.Text node, are explicit requests to edit them here and always show.
function arrange(targets: EditTarget[], template: TemplateInfo, spread: SpreadState, drafts: Record<string, Value>): Shown[] {
  const layout = template.spreads[spread.definition];
  const shown: Shown[] = [];
  const done = new Set<string>();
  for (const target of targets) {
    if (done.has(target.path)) continue;
    // A set item's parameters are its set's (boxDeclaration).
    const declaration = target.scope === 'box' ? boxDeclaration(layout, spread, target.owner!, { beyondMax: true }) : target.scope === 'element' ? layout?.elements[target.owner!] : undefined;
    if (!declaration) {
      done.add(target.path);
      shown.push({ kind: 'field', target, label: target.param.label });
      continue;
    }
    const same = targets.filter((item) => item.scope === target.scope && item.owner === target.owner);
    for (const item of same) done.add(item.path);
    const saved = (target.scope === 'box' ? spread.boxes : spread.elements)[target.owner!]?.params ?? {};
    const values = { ...resolveParams(declaration.parameters, saved),
      ...Object.fromEntries(same.filter(({ path }) => path in drafts).map(({ key, path }) => [key, drafts[path]])) };
    const byKey = new Map(same.map((item) => [item.key, item]));
    const prune = (nodes: ControlNode[]): Shown[] => nodes.flatMap((node): Shown[] => {
      if (node.kind === 'field') {
        const item = byKey.get(node.key);
        return item ? [{ kind: 'field', target: item, label: node.label, ...(node.description ? { description: node.description } : {}) }] : [];
      }
      const children = prune(node.children);
      return children.length ? [{ kind: 'group', label: node.label, ...(node.description ? { description: node.description } : {}), children }] : [];
    });
    shown.push(...prune(controlLayout(declaration.parameters, declaration.controls, values)));
  }
  return shown;
}

// Fields for parameters marked on a node, saved as each is applied, for places that show them beside another
// editor (the selected photo's toolbar).
export function MarkedFields({ project, spread, template, edits, edit, compact = false, page }: {
  page?: PageSide; compact?: boolean; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[]; edit: (change: Edit, notice?: string) => void;
}) {
  const targets = edits.map((path) => resolveEditPath(template, scopeSpread(spread, page)?.definition ?? '', path, page, scopeSpread(spread, page))).filter((target): target is EditTarget => !!target);
  const fields = (items: EditTarget[], inline: boolean) => items.map((target) => <Field compact={inline} key={target.path} param={target.param} value={readEdit(project, spread, target)}
    change={(value) => edit(({ project: files }) => writeEdit(files, spread.id, target, value), target.param.label + ' updated')} />);
  if (!compact) return fields(targets, false);
  // In a bar they follow the same rule as the box's own settings: what fits the row, and the rest under More settings.
  return <div className="compact-fields"><CompactRow items={targets} fits={({ param }) => compactParameter(param)} draw={fields} /></div>;
}

// Edits the selected item in the inspector or, when hidden, at the bottom of the canvas: a node the template marked with `ctx.edit(...)` or
// `ctx.Text`, or a box or element. For a box, `children` is the platform's part (its photo or text) and `title`
// names the box. `compact` draws it as a bar in the same place.
export function EditPopover({ project, spread, template, edits, host, blocked, edit, close, step, actions, title, children, textFallback, docked = false, compact = false, page }: {
  page?: PageSide; project: Project; spread: SpreadState; template: TemplateInfo; edits: string[]; host?: HTMLElement | null;
  blocked?: string; edit: (change: Edit, notice?: string) => void; close: () => void; step: (direction: 1 | -1) => void;
  // One row, as a toolbar like the photo's: a Markdown box's text and settings (EditingBar).
  docked?: boolean; compact?: boolean; actions?: ReactNode; title?: string; children?: ReactNode;
  textFallback?: { parameter: string; text: string; label: string };
}) {
  const panel = useRef<HTMLDivElement>(null);
  const [drafts, setDrafts] = useState<Record<string, Value>>({});
  // Parameters owned by a template-supplied element editor are edited there; the popover offers it as an action.
  const editors = template.spreads[scopeSpread(spread, page)?.definition ?? '']?.elements ?? {};
  const targets = edits.map((path) => resolveEditPath(template, scopeSpread(spread, page)?.definition ?? '', path, page, scopeSpread(spread, page))).filter((target): target is EditTarget =>
    !!target && !(target.scope === 'element' && editors[target.owner!]?.editor?.parameters.includes(target.key)));
  const shown = arrange(targets, template, scopeSpread(spread, page) ?? spread, drafts);
  const visible = shownFields(shown);

  // Values handed to `edit` that the saved project does not show yet. They are not applied again: Return applies a
  // field as it leaves it and then applies the bar, and so does Done after the press that took the focus. The second
  // edit would change nothing and clear the notice of the first.
  const sent = useRef<Record<string, Value>>({});
  function apply(changes: Record<string, Value>) {
    const valid = targets.filter(({ path, param }) => path in changes && isParameterValue(param, changes[path]) &&
      !sameValue(changes[path], readEdit(project, spread, targets.find((target) => target.path === path)!)) &&
      !(path in sent.current && sameValue(sent.current[path], changes[path])));
    if (!valid.length || blocked) return;
    for (const { path } of valid) { typed.current.delete(path); sent.current[path] = changes[path]; }
    edit(({ project: files }) => { for (const target of valid) writeEdit(files, spread.id, target, changes[target.path]); },
      valid.map(({ param }) => param.label).join(', ') + ' updated');
    setDrafts((previous) => ({ ...previous, ...Object.fromEntries(valid.map(({ path }) => [path, changes[path]])) }));
  }
  // Applied values stay shown until the saved project catches up, then the project is the source again.
  useEffect(() => {
    sent.current = {};
    setDrafts((previous) => {
      const pending = Object.entries(previous).filter(([path, value]) => {
        const target = targets.find((item) => item.path === path);
        return target && !sameValue(readEdit(project, spread, target), value);
      });
      return pending.length === Object.keys(previous).length ? previous : Object.fromEntries(pending);
    });
  }, [project]);
  // Text and numbers that were typed and not applied yet. Escape asks before it discards them, as in the text bar;
  // choices apply at once and have nothing to lose. While the question is open, the field losing focus to it does not
  // apply the typing (`held`); Done, Return and a click outside still do.
  const typed = useRef(new Set<string>());
  const held = useRef<string[]>([]);
  const [asking, setAsking] = useState<{ subject: string; focus: HTMLElement | null }>();
  const pendingTyping = () => targets.filter((target) => typed.current.has(target.path) && target.path in drafts && !sameValue(drafts[target.path], readEdit(project, spread, target)));
  function keepEditing() {
    const focus = asking?.focus;
    held.current = [];
    setAsking(undefined);
    if (focus?.isConnected) focus.focus({ preventScroll: true });
  }
  // Asks before typed values are discarded; with none, closes.
  function leave() {
    const pending = pendingTyping();
    if (!pending.length) { close(); return; }
    held.current = pending.map(({ path }) => path);
    setAsking({ subject: pending.map(({ path, param }) => visible.find(({ target }) => target.path === path)?.label ?? param.label).join(', '),
      focus: document.activeElement instanceof HTMLElement ? document.activeElement : null });
  }
  const commit = () => apply(drafts);
  // Done and Close apply what was typed. While editing is paused nothing can be applied, so they ask as Escape does.
  const finish = () => { if (blocked) leave(); else { commit(); close(); } };
  const latest = useRef(commit);
  latest.current = commit;
  const paused = useRef(blocked);
  paused.current = blocked;

  // Clicking outside applies typed values and closes.
  useEffect(() => {
    function outside(event: PointerEvent) {
      if (paused.current || adjustsInspector(event.target) || panel.current?.contains(event.target as Node)) return;
      latest.current();
      close();
    }
    document.addEventListener('pointerdown', outside, true);
    return () => document.removeEventListener('pointerdown', outside, true);
  }, [close]);

  // Focus the selected item's first control without scrolling the book to the floating panel.
  useLayoutEffect(() => {
    if (!host) return;
    (panel.current?.querySelector<HTMLElement>('[data-autofocus]') ??
      panel.current?.querySelector<HTMLElement>('fieldset :is(select, input, textarea, button):not(:disabled)'))?.focus({ preventScroll: true });
  }, [host]);

  // Going on to another control answers the question: keep editing.
  function resume(target: EventTarget) {
    if (!asking || (target as Element).closest?.('[role="alertdialog"]')) return;
    held.current = [];
    setAsking(undefined);
  }

  function keys(event: KeyboardEvent) {
    if (composingKey(event.nativeEvent)) return;
    const multiline = (event.target as HTMLElement).tagName === 'TEXTAREA';
    if (event.key === 'Escape') {
      event.preventDefault();
      if (asking) { keepEditing(); return; }
      leave();
    } else if (blocked) return;
    else if (appliesOnReturn(event, multiline)) {
      // Plain Return on a button, a menu or a link presses it, as anywhere else.
      if (!event.metaKey && !event.ctrlKey && (event.target as HTMLElement).closest('button, select, summary, a[href]')) return;
      event.preventDefault();
      commit();
      close();
    } else if (event.key === 'Tab' && visible.length === 1) {
      event.preventDefault();
      commit();
      step(event.shiftKey ? -1 : 1);
    }
  }

  // A box or element target is titled after the box or element, such as "Story" or "Calendar grid".
  function ownerLabel() {
    const owner = visible.map(({ target }) => target).find(({ scope }) => scope === 'element' || scope === 'box');
    const layout = template.spreads[spread.definition];
    if (!owner || !layout) return undefined;
    // A set item is titled as its set names it, such as "Phone photos 3" (boxDeclaration).
    return owner.scope === 'element' ? layout.elements[owner.owner!]?.label : boxDeclaration(layout, spread, owner.owner!, { beyondMax: true })?.label;
  }
  if (!host || (!visible.length && !actions && !children)) return null;
  const [only] = visible;
  const heading: ReactNode = title ?? (visible.length === 1
    ? <>{only.label}{scopeLabel[only.target.scope] && <span className="muted"> · {scopeLabel[only.target.scope]}</span>}</>
    : ownerLabel() ?? 'Edit');
  let index = 0;
  const render = (items: Shown[], inline = false): ReactNode => items.map((item, i) => {
    if (item.kind === 'group') {
      return <fieldset key={'group ' + i + ' ' + item.label} className="control-group">
        <legend>{item.label}</legend>
        {item.description && <p className="control-description">{item.description}</p>}
        {render(item.children)}
      </fieldset>;
    }
    const { target, label, description } = item;
    const first = index++ === 0;
    return <div className={inline ? 'ep-field compact-field' : 'ep-field'} title={inline ? label : undefined} key={target.path}>
      {!inline && (visible.length > 1 || (docked && title)) && target.param.type !== 'boolean' && <span className="ep-label">{label}
        {scopeLabel[target.scope] && <span className="muted"> · {scopeLabel[target.scope]}</span>}</span>}
      <ParamControl param={label === target.param.label ? target.param : { ...target.param, label }} value={readEdit(project, spread, target)}
        draft={drafts[target.path]} autoFocus={first} compact={inline} commitOnBlur
        setDraft={(value) => {
          if (target.param.type === 'string' || target.param.type === 'number' || target.param.type === 'integer') typed.current.add(target.path);
          // Typing on answers the question: keep editing.
          if (asking) { held.current = []; setAsking(undefined); }
          delete sent.current[target.path];
          setDrafts((previous) => ({ ...previous, [target.path]: value }));
        }}
        apply={(value) => { if (!held.current.includes(target.path)) apply({ [target.path]: value }); }} />
      {description && <small className="field-description">{description}</small>}
      {textFallback?.parameter === target.path && <small className="field-description">
        {String(drafts[target.path] ?? readEdit(project, spread, target)).trim() ? 'Leave empty to use ' : 'Using '}
        {textFallback.label}: {textFallback.text}
      </small>}
    </div>;
  });
  return createPortal(<div ref={panel} className={(docked ? 'inspector selection-editor edit-popover' : 'item-controls edit-popover') + (compact ? ' editing-bar edit-popover-compact' : '')} role={compact ? 'toolbar' : 'dialog'} aria-label={'Edit ' + (title ?? visible.map(({ label }) => label).join(', '))} title={blocked || undefined}
    onKeyDown={keys} onPointerDown={(event) => { event.stopPropagation(); resume(event.target); }} onFocus={(event) => resume(event.target)}
    onClick={(event) => event.stopPropagation()} onDoubleClick={(event) => event.stopPropagation()}
    onMouseMove={(event) => event.stopPropagation()} onMouseLeave={(event) => event.stopPropagation()}
    onDragOver={(event) => { event.preventDefault(); event.stopPropagation(); }}
    onDragLeave={(event) => event.stopPropagation()}
    onDrop={(event) => { event.preventDefault(); event.stopPropagation(); }}>
    {!compact && <div className="ep-head">
      <span>{heading}</span>
      {docked ? <button type="button" className="primary" onClick={finish}>{title ? 'Done' : 'Close'}</button> : <CloseButton close={finish} />}
    </div>}
    {docked && blocked && <p role="status">{blocked}</p>}
    <fieldset className={compact ? 'ep-compact-row' : undefined} disabled={!!blocked}>
      {children}
      {compact ? <CompactRow items={shown} fits={(item) => item.kind === 'field' && compactParameter(item.target.param)} draw={render}
        typing={(items) => { const paths = shownFields(items).map(({ target }) => target.path); return pendingTyping().some(({ path }) => paths.includes(path)); }} /> : render(shown)}
    </fieldset>
    {asking && <DiscardPrompt inline={!compact} subject={asking.subject} keep={keepEditing} discard={close} />}
    {compact && <DoneButton shortcut="↩" done={finish} />}
    {actions && !blocked && <div className="ep-actions">{actions}</div>}
  </div>, host);
}
