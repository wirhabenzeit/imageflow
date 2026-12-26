/**
 * Where a stack names a line of the template, from the bundle's esbuild source map: `templateLocation` of
 * desktop/source-location.ts for the page, which has no `node:module`. The native app's Book check asks it.
 */
export type TemplateLocation = { path: string; line: number; column: number };
type Segment = { line: number; column: number; source?: number; originalLine?: number; originalColumn?: number };

const digits = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/** The segments of a source map's `mappings` (version 3), in the order of the generated file. */
function segments(mappings: string): Segment[] {
  const found: Segment[] = [];
  let source = 0, originalLine = 0, originalColumn = 0;
  mappings.split(';').forEach((text, line) => {
    let column = 0;
    for (const part of text ? text.split(',') : []) {
      const values: number[] = [];
      for (let at = 0, value = 0, shift = 0; at < part.length; at += 1) {
        const digit = digits.indexOf(part[at]);
        value += (digit & 31) * 2 ** shift;
        if (digit & 32) { shift += 5; continue; }
        values.push(value % 2 ? -Math.floor(value / 2) : value / 2);
        value = shift = 0;
      }
      column += values[0];
      if (values.length < 4) { found.push({ line, column }); continue; }
      source += values[1]; originalLine += values[2]; originalColumn += values[3];
      found.push({ line, column, source, originalLine, originalColumn });
    }
  });
  return found;
}

/** A path from the book's folder for a source named relative to the bundle, which sits in template/. */
function templatePath(source: string) {
  const plain = source.replace(/^file:\/\//, '');
  if (plain.includes(':') || plain.startsWith('/')) return undefined;
  const steps: string[] = [];
  for (const step of ('template/' + plain).split('/')) {
    if (step === '..') steps.pop(); else if (step && step !== '.') steps.push(step);
  }
  const path = steps.join('/');
  return path.startsWith('template/') ? path : undefined;
}

/** `map` is the text of `template.js.map`. Undefined for one that cannot be read. */
export function templateLocator(map: string) {
  let parsed: { sources: string[]; mappings: string };
  try { parsed = JSON.parse(map); } catch { return undefined; }
  if (!Array.isArray(parsed?.sources) || typeof parsed.mappings !== 'string') return undefined;
  const all = segments(parsed.mappings);
  return (stack: string | undefined): TemplateLocation | undefined => {
    for (const frame of stack?.matchAll(/\/template\/template\.js:(\d+):(\d+)/g) ?? []) {
      const line = Number(frame[1]) - 1, column = Number(frame[2]) - 1;
      // The last segment at or before the place.
      let low = 0, high = all.length - 1, at = -1;
      while (low <= high) {
        const middle = (low + high) >> 1, segment = all[middle];
        if (segment.line < line || (segment.line === line && segment.column <= column)) { at = middle; low = middle + 1; } else high = middle - 1;
      }
      const entry = all[at];
      if (entry?.source === undefined) continue;
      const path = templatePath(parsed.sources[entry.source] ?? '');
      if (path) return { path, line: entry.originalLine! + 1, column: entry.originalColumn! + 1 };
    }
    return undefined;
  };
}
