import { useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { renderOrigin, renderTarget } from './desktop';
import type { TemplateInfo } from './desktop';
import { scopeSpread } from './project';
import type { PageSide, SpreadState, Values } from './project';
import { familyLayouts } from './layouts';
import type { FamilyAxis } from './inspector-model';
import { useEditorFrame } from './editor-frame';
import { Choice } from './choice';

// A family keeps one frame while choices save. Its context follows the book without resetting height or focus.
// When its frame fails, the error stays and the family's declared axes are drawn below it, the control a `choices` picker
// has (`axes`, from the inspector model); a component-only picker has none and keeps the error line alone (ADR 0016).
export function LayoutFamilyPicker({ project, template, spread, params, family, axes = [], readOnly, blocked, page, chooseLayout, onShowing }: {
  project: string; template: TemplateInfo; spread: SpreadState; params: Values; family: string; axes?: readonly FamilyAxis[]; readOnly: boolean; blocked?: string;
  page?: PageSide; chooseLayout: (definition: string) => void;
  // Called once the frame shows the saved choice, so a picker it replaces can stay on show until then (F-035).
  onShowing?: () => void;
}) {
  const declared = template.layoutFamilies?.[family];
  const selected = scopeSpread(spread, page);
  const current = spread.split && !page ? '' : selected?.definition ?? '';
  const variants = familyLayouts(template.spreads, family);
  const frame = useRef<HTMLIFrameElement>(null);
  const applied = useRef<string>(undefined);
  const [opened] = useState(() => JSON.stringify([declared, variants]));
  const stale = JSON.stringify([declared, variants]) !== opened;
  const [source] = useState(() => renderOrigin + '/render/' + project + '?view=layout-picker&spread=' + encodeURIComponent(spread.id) +
    '&family=' + encodeURIComponent(family) + (page ? '&page=' + page : '') + (readOnly ? '&readonly' : ''));
  const title = declared?.picker?.label ?? declared?.label ?? family;
  const choose = (reported: unknown) => {
    const next = reported && typeof reported === 'object' ? (reported as { layout?: unknown }).layout : undefined;
    if (failed || stale || blocked || readOnly || next === (applied.current ?? current)) return;
    if (typeof next !== 'string' || !variants.includes(next)) {
      setError('The picker must choose a layout from ' + (declared?.label ?? family) + '.');
      return;
    }
    applied.current = next;
    chooseLayout(next);
  };
  const { height, ready, error, setError, failed } = useEditorFrame(frame,
    { draft: choose, done: choose, cancel: () => frame.current?.blur() }, undefined,
    { initialHeight: 28, minimumHeight: 1, focusOnReady: false });
  const disabled = readOnly || stale || !!blocked || failed;
  const contextKey = JSON.stringify([current, page, params, disabled]);
  useEffect(() => {
    if (!ready) return;
    frame.current?.contentWindow?.postMessage({ type: 'layout-picker-state', saved: current, document: params, readOnly: disabled }, renderTarget);
    if (applied.current === current) applied.current = undefined;
  }, [ready, contextKey]);
  const showing = useRef(onShowing);
  showing.current = onShowing;
  // The field shows once its frame has drawn the saved choice: before, the frame was an empty, white box for a moment.
  // Nearly transparent, not hidden, so Chromium paints the frame meanwhile.
  const [drawn, setDrawn] = useState(false);
  useEffect(() => {
    if (!ready && !failed) return;
    // The frame draws the state it was just sent in its next frame, and reports its new height after that.
    let second = 0;
    const first = requestAnimationFrame(() => { second = requestAnimationFrame(() => { setDrawn(true); showing.current?.(); }); });
    return () => { cancelAnimationFrame(first); cancelAnimationFrame(second); };
  }, [ready, failed]);
  return <div className="field layout-family-field" role="region" aria-label={title} aria-disabled={readOnly || stale || !!blocked || (failed && axes.length === 0)} aria-busy={!ready || undefined} title={blocked}
    style={drawn ? undefined : { opacity: .01 }}>
    <span className="field-name">{title}</span>
    <iframe ref={frame} className="element-editor-frame" inert={disabled} title={title} src={source} style={failed && axes.length ? { display: 'none' } : { height }} />
    {stale && <p className="error-text" role="alert">Layouts changed. Reopen the picker.</p>}
    {error && !stale && <p className="error-text" role="alert">{error}</p>}
    {failed && !stale && <FamilyAxes axes={axes} current={current} readOnly={readOnly} blocked={blocked} chooseLayout={chooseLayout} />}
  </div>;
}

// A family whose picker is a `choice` or multi-axis `choices`: the app's own segmented controls, drawn at once, with no
// frame or template code, from the axes the inspector model describes (`model.family.axes`). Each axis is one control;
// choosing a value picks the variant that has it and the other axes' current values (the option's `definition`), so the
// variant changes along one axis at a time. `current` is the layout the sheet or page has now.
export function FamilyChoice({ template, family, axes, current, readOnly, blocked, chooseLayout }: {
  template: TemplateInfo; family: string; axes: readonly FamilyAxis[]; current: string; readOnly: boolean; blocked?: string; chooseLayout: (definition: string) => void;
}) {
  const declared = template.layoutFamilies?.[family];
  if (!declared || !axes.length) return null;
  // The choices draw their own labelled fields, spaced like the settings below them.
  return <div className="layout-family-field" role="region" aria-label={declared.picker?.label ?? declared.label} title={blocked}>
    <FamilyAxes axes={axes} current={current} readOnly={readOnly} blocked={blocked} chooseLayout={chooseLayout} />
  </div>;
}

// The segmented controls of a family's axes, one each, with no frame or template code.
function FamilyAxes({ axes, current, readOnly, blocked, chooseLayout }: {
  axes: readonly FamilyAxis[]; current: string; readOnly: boolean; blocked?: string; chooseLayout: (definition: string) => void;
}) {
  return axes.map((axis, index) => {
    // In the order the axis names them; the template check makes sure every value is some variant's.
    const options = axis.options.map(({ definition, label }) => ({ value: definition, label }));
    return <Choice key={axis.tag + index} label={axis.label} value={axis.options.find(({ value }) => value === axis.current)?.definition} options={options} disabled={readOnly || !!blocked}
      onChange={(next) => { if (next !== current) chooseLayout(next); }} />;
  });
}

// Keeps the picker on show until the one replacing it, for another spread, page or family, shows its choice: a new
// frame starts empty, so after a layout change the choice was blank for a moment (beta finding F-035). The previous
// picker is inert meanwhile, and the new one loads invisibly on top of it.
export function HeldPicker({ id, children }: { id: string; children: (showing: () => void) => ReactNode }) {
  const [shown, setShown] = useState(id);
  const nodes = useRef(new Map<string, ReactNode>());
  nodes.current.set(id, children(() => setShown(id)));
  for (const key of nodes.current.keys()) if (key !== id && key !== shown) nodes.current.delete(key);
  const held = shown !== id && nodes.current.has(shown);
  return <div className="held-picker">
    {held && <div key={shown} inert>{nodes.current.get(shown)}</div>}
    <div key={id} className={held ? 'held-picker-pending' : undefined} aria-hidden={held || undefined}>{nodes.current.get(id)}</div>
  </div>;
}
