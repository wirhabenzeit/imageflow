import type { ResolvedFormat } from './format';
import type { Rect } from './geometry';
import { pageSides, scopeSpread } from './project';
import type { PageSide, RenderProject, SpreadState } from './project';
import { spreadValues } from './template';
import type { FacingBox, FacingElement, FacingPage, FlowPosition, Template } from './template';

const opposite = (side: PageSide): PageSide => side === 'left' ? 'right' : 'left';
const roundMm = (value: number) => Math.round(value * 100) / 100;

function deepFreeze<T>(value: T): T {
  if (value && typeof value === 'object' && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const child of Object.values(value)) deepFreeze(child);
  }
  return value;
}

export type FacingPlan = {
  /** Split spreads where exactly one side called `ctx.facing()` and the other side has a drawn layout. */
  toResolve: { spread: SpreadState; requester: PageSide; facing: PageSide }[];
  /** Split spreads where both pages called `ctx.facing()`, reported as `facing-cycle`. */
  cycles: { spread: string; page: PageSide }[];
};

/**
 * Decides which split sheets need a second pass after pass 1 recorded `ctx.facing()` calls.
 * Non-split spreads (including single end pages) and pages facing a blank page need no second pass.
 */
export function planFacingPass(spreads: readonly SpreadState[], requested: ReadonlySet<string>): FacingPlan {
  const toResolve: FacingPlan['toResolve'] = [];
  const cycles: FacingPlan['cycles'] = [];
  for (const spread of spreads) {
    if (!spread.split) continue;
    const asked = pageSides.filter((side) => requested.has(spread.id + ':' + side));
    if (asked.length === 0) continue;
    if (asked.length === 2) {
      for (const page of pageSides) cycles.push({ spread: spread.id, page });
      continue;
    }
    const requester = asked[0];
    const facing = opposite(requester);
    if (!spread.pages?.[facing]?.definition) continue;
    toResolve.push({ spread, requester, facing });
  }
  return { toResolve, cycles };
}

/**
 * Measures one rendered page (`.if-page`) of a split sheet into a frozen `FacingPage` snapshot in that page's
 * page-local trim millimetres, combined with its resolved page, box and element parameters.
 */
export function measureFacingPage(
  pageEl: HTMLElement,
  spread: SpreadState,
  side: PageSide,
  book: RenderProject,
  template: Template,
  format: ResolvedFormat,
  positions: Record<string, FlowPosition>,
): FacingPage | undefined {
  const state = scopeSpread(spread, side);
  if (!state?.definition || !Object.hasOwn(template.spreads, state.definition)) return undefined;
  const pageBounds = pageEl.getBoundingClientRect();
  if (!(pageBounds.width > 0) || !(pageBounds.height > 0)) return undefined;
  const scale = format.trim.width / pageBounds.width;
  const rectIn = (node: HTMLElement): Rect => {
    const r = node.getBoundingClientRect();
    return {
      x: roundMm((r.left - pageBounds.left) * scale),
      y: roundMm((r.top - pageBounds.top) * scale),
      width: roundMm(r.width * scale),
      height: roundMm(r.height * scale),
    };
  };
  const values = spreadValues(book, template, state, positions, side);
  const extraRects = new Map<string, { order: number; rect: Rect }[]>();
  for (const node of pageEl.querySelectorAll<HTMLElement>('[data-box-rect]')) {
    const id = node.dataset.boxRect;
    if (!id) continue;
    const list = extraRects.get(id) ?? extraRects.set(id, []).get(id)!;
    list.push({ order: Number(node.dataset.rect) || 0, rect: rectIn(node) });
  }
  const captions = new Map<string, Rect>();
  for (const node of pageEl.querySelectorAll<HTMLElement>('[data-caption]')) {
    const id = node.dataset.caption;
    if (!id || captions.has(id)) continue;
    const rect = rectIn(node);
    if (rect.width > 0 && rect.height > 0) captions.set(id, rect);
  }
  const boxes: Record<string, FacingBox> = {};
  for (const node of pageEl.querySelectorAll<HTMLElement>('[data-box]')) {
    const id = node.dataset.box;
    if (!id || Object.hasOwn(boxes, id)) continue;
    const kind = node.dataset.boxType === 'markdown' ? 'markdown' : 'photo';
    const rect = rectIn(node);
    const more = extraRects.get(id)?.sort((a, b) => a.order - b.order).map((entry) => entry.rect);
    const captionRect = captions.get(id);
    const setId = node.dataset.set;
    const resolved = setId
      ? values.boxes[setId]?.items?.find((item) => item.id === id)
      : values.boxes[id];
    const params = structuredClone(resolved?.params ?? {});
    boxes[id] = {
      kind,
      rect,
      ...(more?.length ? { rects: [rect, ...more] } : {}),
      ...(captionRect ? { captionRect } : {}),
      ...(kind === 'photo' ? { photo: resolved?.photo ? structuredClone(resolved.photo) : null } : {}),
      params,
    };
  }
  const elements: Record<string, FacingElement> = {};
  for (const node of pageEl.querySelectorAll<HTMLElement>('[data-element]')) {
    const id = node.dataset.element;
    if (!id || Object.hasOwn(elements, id)) continue;
    elements[id] = {
      rect: rectIn(node),
      params: structuredClone(values.elements[id]?.params ?? {}),
    };
  }
  return deepFreeze({
    layout: state.definition,
    side,
    params: structuredClone(values.params),
    boxes,
    elements,
  });
}
