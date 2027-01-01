import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import ts from 'typescript';
import catalog from '../../mac/Tests/AgentsTests/Fixtures/mcp-catalog.json';
import formats from '../../mac/Tests/BookCoreTests/Fixtures/saved-formats.json';
import { capabilities, contract1Capabilities, runtimeExports } from '../../src/runtime-exports';

// The surfaces that existing books, templates and agents depend on, as plain JSON for tests/compat/api-snapshot.json.
// Descriptions and doc comments are left out, so rewording help text is not reported as an API change.

type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

function withoutDescriptions(value: unknown): Json {
  if (Array.isArray(value)) return value.map(withoutDescriptions);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'description' && key !== '$schema')
      .map(([key, entry]) => [key, withoutDescriptions(entry)]));
  }
  return value as Json;
}

// Each top-level declaration of a shipped .d.ts file, printed without comments, keyed by its name.
function declarations(path: string) {
  const source = ts.createSourceFile(path, readFileSync(path, 'utf8'), ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const printer = ts.createPrinter({ removeComments: true });
  const result: Record<string, string> = {};
  source.statements.forEach((statement, index) => {
    const name = (statement as { name?: ts.Node }).name;
    let key = name ? name.getText(source) : ts.SyntaxKind[statement.kind] + ' #' + index;
    // Overloads share a name.
    for (let n = 2; Object.hasOwn(result, key); n++) key = (name ? name.getText(source) : key) + ' (' + n + ')';
    result[key] = printer.printNode(ts.EmitHint.Unspecified, statement, source).replace(/\s+/g, ' ');
  });
  return result;
}

export function apiSurface(root: string) {
  return {
    // What the app reads and writes as a book and in sync (mac/Sources/BookCore): a Swift test fails while the file is not that.
    bookFormat: formats.bookFormat as unknown as Json,
    syncFormat: formats.syncFormat as unknown as Json,
    templateApi: {
      runtimeExports: [...runtimeExports],
      contract1Capabilities: [...contract1Capabilities],
      capabilities: [...capabilities],
      declarations: Object.fromEntries(['imageflow.d.ts', 'jsx-runtime.d.ts', 'assets.d.ts', 'react.d.ts']
        .map((file) => [file, declarations(join(root, 'authoring', file))])),
    },
    // What the app answers to `tools/list` (mac/Sources/Agents): a Swift test fails while the file is not that.
    mcp: Object.fromEntries(catalog.tools.map(({ name, annotations, inputSchema, outputSchema }) =>
      [name, { readOnly: annotations.readOnlyHint, input: withoutDescriptions(inputSchema), output: withoutDescriptions(outputSchema) }])),
  };
}

export type ApiSurface = ReturnType<typeof apiSurface>;

// Leaf values by JSON path, for reporting what was added, removed or changed between two surfaces. A list of plain
// values (capabilities, enum members, required fields) is a set: each member is its own path.
export function flatten(value: unknown, path = '', into: Record<string, string> = {}) {
  const at = (key: string) => path ? path + ' › ' + key : key;
  if (Array.isArray(value) && value.every((item) => item === null || typeof item !== 'object')) {
    if (!value.length) into[path] = '[]';
    for (const item of value) into[at(JSON.stringify(item))] = 'listed';
  } else if (value && typeof value === 'object') {
    const entries = Object.entries(value);
    if (!entries.length) into[path] = JSON.stringify(value);
    for (const [key, entry] of entries) flatten(entry, at(key), into);
  } else {
    into[path] = JSON.stringify(value);
  }
  return into;
}

// What a saved format says after `before` that refuses a book or record `before` took, by JSON path. In the words of the
// Swift schemas (DescribedShape.swift) every word of a shape restricts it, so a new one does, and so does a further rule.
// What only takes more does not: an option of an `enum`, an alternative of an `anyOf`, a field that may be missing.
type Tree = { [key: string]: unknown };
const isTree = (value: unknown): value is Tree => !!value && typeof value === 'object' && !Array.isArray(value);
function narrowedShape(before: unknown, after: unknown, path: string): string[] {
  if (!isTree(before) || !isTree(after)) return [];
  return Object.entries(after).flatMap(([word, now]) => {
    const at = path + ' › ' + word, then = before[word];
    if (!Object.hasOwn(before, word)) return [at];
    if (word === 'fields') {
      const fields = then as Record<string, Tree>;
      return Object.entries(now as Record<string, Tree>).flatMap(([name, field]) => Object.hasOwn(fields, name)
        ? narrowedShape(fields[name].value, field.value, at + ' › ' + name + ' › value')
        : field.missing === 'refused' ? [at + ' › ' + name] : []);
    }
    if (!Array.isArray(then) || !Array.isArray(now)) return narrowedShape(then, now, at);
    if (word === 'rules') return now.filter((rule) => !then.includes(rule)).map((rule) => at + ' › ' + JSON.stringify(rule));
    if (word !== 'anyOf' && word !== 'allOf') return [];
    return now.flatMap((shape, index) => index < then.length ? narrowedShape(then[index], shape, at + ' › ' + index)
      : word === 'allOf' ? [at + ' › ' + index] : []);
  });
}
// A format version and a kind of record hold shapes; a new one of either has no books or records yet.
function narrowedFormat(before: unknown, after: unknown, path = ''): string[] {
  if (!isTree(before) || !isTree(after)) return [];
  return Object.entries(after).filter(([key]) => Object.hasOwn(before, key)).flatMap(([key, now]) => {
    const at = path ? path + ' › ' + key : key;
    return isTree(now) && Object.hasOwn(now, 'type') ? narrowedShape(before[key], now, at) : narrowedFormat(before[key], now, at);
  });
}

/** `narrowed`: what was added to a saved format and refuses books or records that were valid. `added` is the rest. */
export type SurfaceChanges = { section: string; added: string[]; narrowed: string[]; removed: string[]; changed: string[] };

const savedFormats = ['bookFormat', 'syncFormat'];

export function compareSurfaces(before: unknown, after: unknown): SurfaceChanges[] {
  const sections = new Set([...Object.keys(before ?? {}), ...Object.keys(after ?? {})]);
  return [...sections].map((section) => {
    const [then, now] = [before, after].map((surface) => (surface as Tree | undefined)?.[section]);
    const [a, b] = [flatten(then), flatten(now)], saved = savedFormats.includes(section);
    const refusing = saved ? narrowedFormat(then, now) : [];
    const narrows = (key: string) => refusing.some((path) => key === path || key.startsWith(path + ' › '));
    // `newest` rises with a format version that is added beside the others.
    const extended = (key: string) => saved && key === 'newest' && Number(b[key]) > Number(a[key]) && isTree(now) && Object.hasOwn(now, b[key]) && !Object.hasOwn(then as Tree, b[key]);
    const added = Object.keys(b).filter((key) => !Object.hasOwn(a, key) || extended(key));
    return {
      section,
      added: added.filter((key) => !narrows(key)),
      narrowed: added.filter(narrows),
      removed: Object.keys(a).filter((key) => !Object.hasOwn(b, key)),
      changed: Object.keys(b).filter((key) => Object.hasOwn(a, key) && a[key] !== b[key] && !extended(key)),
    };
  }).filter(({ added, narrowed, removed, changed }) => added.length + narrowed.length + removed.length + changed.length);
}

/** The changes a frozen surface does not allow: an entry that was removed or changed, or that makes a saved format refuse what it took. Other additions extend it. */
export const breakingChanges = (changes: SurfaceChanges[]) => changes.filter(({ narrowed, removed, changed }) => narrowed.length + removed.length + changed.length);
