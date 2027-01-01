import type { Issue } from './render-status';
import type { PageSide } from './project';

// How long each layout of the book's template takes to render, for the Book check's `layout-slow` warning. The time is
// the template's own synchronous work: its `render` and the components it returns. Photos, <RenderedImage> drawings
// (maps, their network), text flow and page layout run after it and are not counted.

/**
 * A layout that takes this long on one sheet is reported. The slowest sheet of the sample books takes about 10 ms, and
 * under 50 ms on the throttled cores of a loaded Mac, so a busy machine or a slow CI runner does not bring an ordinary
 * layout here, while one that is this slow is felt whenever its sheet opens.
 */
export const slowLayoutMs = 500;

export type LayoutTime = { spread: string; page?: PageSide; layout: string; ms: number };
type Pass = { times: Map<string, LayoutTime>; counted: WeakSet<object>; credit: number };
let pass: Pass | undefined;

/** Starts measuring a render of the book. The times are complete once React has rendered it. */
export function measureLayouts(): ReadonlyMap<string, LayoutTime> {
  pass = { times: new Map(), counted: new WeakSet(), credit: 0 };
  return pass.times;
}
/** Renders from here on, such as an export's, are not measured. */
export function stopMeasuringLayouts() { pass = undefined; }

// Time spent, plus that of the memoized results found in the cache (`countMemoized`).
const clock = () => performance.now() + (pass?.credit ?? 0);

/** Starts the time of one layout; the returned function ends it. Undefined while nothing is measured. */
export function layoutTimer(spread: string, page: PageSide | undefined, layout: string): (() => void) | undefined {
  if (!pass) return undefined;
  const { times } = pass, started = clock();
  return () => {
    const ms = clock() - started, key = spread + '\u0000' + (page ?? '');
    // A page that reads its facing page renders twice, the first time without it: the longer one is the real work.
    if (ms > (times.get(key)?.ms ?? -1)) times.set(key, { spread, ...(page ? { page } : {}), layout, ms });
  };
}

/** Rendered after a layout's content. React renders depth first, so everything the layout returned has rendered by then. */
export function LayoutTimeEnd({ end }: { end: () => void }) {
  end();
  return null;
}

/**
 * A memoize() result with the time it took to calculate. The live Book check keeps its frame, and so its cached results,
 * across edits, while check_book starts fresh. The first use of a result in a render counts its time in both, so they
 * report the same and a warning does not go with the next edit.
 */
export type Memoized<T> = { value: T; ms: number };
export function calculated<T>(calculate: () => T): Memoized<T> {
  const started = clock();
  const entry = { value: calculate(), ms: 0 };
  entry.ms = clock() - started;
  pass?.counted.add(entry);
  return entry;
}
export function countMemoized(entry: Memoized<unknown>) {
  if (!pass || pass.counted.has(entry)) return;
  pass.counted.add(entry);
  pass.credit += entry.ms;
}

/** The warnings for layouts that take too long; `located` places a finding on its sheet. */
export function slowLayoutWarnings(times: Iterable<LayoutTime>, located: (spread: string, message: string) => Issue): Issue[] {
  return [...times].filter(({ ms }) => ms >= slowLayoutMs).map(({ spread, page, layout, ms }) => ({
    ...located(spread, 'Layout ' + layout + ' takes ' + (ms / 1000).toFixed(1) + ' s to render, so this sheet is slow to open.'),
    code: slowLayoutCode, ...(page ? { page } : {}), details: { layout, renderMs: Math.round(ms) },
    suggestion: 'Do work that does not depend on the candidate once per render, before the loop or search that tries candidates, and wrap ' +
      'pure calculations that repeat, such as parsing a file or fitting the same title, in memoize().',
  }));
}
export const slowLayoutCode = 'layout-slow';
