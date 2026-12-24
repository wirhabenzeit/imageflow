import { mcpFormerToolNames, mcpOutputSchemas, mcpToolSchemas, mcpTools, parseMcpArguments } from '../../../../src/mcp-contract';
import type { McpToolName } from '../../../../src/mcp-contract';
import { calls, texts } from './calls';
import { results } from './results';

// A case is a call that is written down in calls.ts, or one of them with one value in it changed: `at` leads to the
// value, which is taken out (`remove`) or replaced by `set`. `{ "$repeat": [item, times] }` stands for a long text or
// list. `error` is the message of a refused call. An accepted one has `data`, the arguments a tool gets, where they
// differ from those sent.
type Path = (string | number)[];
type Change = { at: Path; set?: unknown; remove?: true };

type Repeat = { $repeat: [unknown, number] };
const repeat = (item: unknown, times: number): Repeat => ({ $repeat: [item, times] });
/** The value a case means. */
function expanded(value: unknown): unknown {
  const [item, times] = (value as Repeat | null)?.$repeat ?? [];
  if (times === undefined) return value;
  return typeof item === 'string' ? item.repeat(times) : Array.from({ length: times }, () => item);
}

// What stands in for each value: every type, and what limits and formats tell apart.
const replacements: unknown[] = [null, true, 0, -1, 1.5, 21, 101, 1e16, '', '$new', 'no id!', 'constructor', repeat('a', 129), repeat('a', 257), [], ['a'], ['b', 2], repeat('a', 101), {}, { a: 1 }];

function changed(args: unknown, { at, set, remove }: Change): unknown {
  const copy = structuredClone({ args }) as Record<string, unknown>;
  const path = ['args', ...at], key = path.pop()!;
  const parent = path.reduce<unknown>((value, step) => (value as Record<string | number, unknown>)[step], copy) as Record<string | number, unknown>;
  if (remove) delete parent[key]; else parent[key] = expanded(set);
  return copy.args;
}

/** Every value in the arguments, by its path; the third and later items of a list are like the second. */
function places(value: unknown, path: Path = []): Path[] {
  const inside = Array.isArray(value) ? value.slice(0, 2).map((item, index): [number, unknown] => [index, item]) : typeof value === 'object' && value !== null ? Object.entries(value) : [];
  return [path, ...inside.flatMap(([key, item]) => places(item, [...path, key]))];
}
const valueAt = (value: unknown, path: Path) => path.reduce<unknown>((inner, step) => (inner as Record<string | number, unknown>)[step], value);

function changes(args: unknown, within: Path): Change[] {
  // The name of an operation is varied in one call only: its message lists all of them.
  return places(args).filter((path) => within.every((step, index) => path[index] === step) && (path.at(-1) !== 'op' || !within.length)).flatMap((at): Change[] => {
    const value = valueAt(args, at), isObject = typeof value === 'object' && value !== null && !Array.isArray(value);
    return [...(at.length && typeof at.at(-1) === 'string' ? [{ at, remove: true as const }] : []), ...replacements.map((set) => ({ at, set })),
      ...(isObject ? [{ at: [...at, 'later'], set: 1 }] : [])];
  });
}

function answer(tool: string, args: unknown): { error: string } | { data?: unknown } {
  let data: unknown;
  try { data = parseMcpArguments(tool, args).args; } catch (error) { return { error: (error as Error).message }; }
  return JSON.stringify(data) === JSON.stringify(args) ? {} : { data };
}

const lines = (items: unknown[]) => items.length ? '[\n' + items.map((item) => JSON.stringify(item)).join(',\n') + '\n]' : '[]';

export function fixtureFiles(): { path: string; text: string; report: object }[] {
  const folder = 'mac/Tests/AgentsTests/Fixtures/';
  const files = mcpTools.map(({ name }): { path: string; text: string; report: object } => {
    const written = calls[name], cases: object[] = [];
    for (const [call, { args, vary }] of written.entries()) {
      cases.push({ call, ...answer(name, args) });
      if (vary) for (const change of changes(args, vary)) cases.push({ call, ...change, ...answer(name, changed(args, change)) });
    }
    // No arguments at all, and values JSON.stringify would not write.
    cases.push(answer(name, undefined));
    for (const text of texts[name] ?? []) cases.push({ text, ...answer(name, JSON.parse(text)) });
    const refused = cases.filter((item) => 'error' in item).length;
    return { path: folder + 'arguments/' + name + '.json', report: { accepted: cases.length - refused, refused },
      text: '{\n"calls": ' + lines(written.map(({ args }) => args)) + ',\n"cases": ' + lines(cases) + '\n}\n' };
  });
  const names = [...Object.keys(mcpToolSchemas), ...Object.keys(mcpFormerToolNames), 'open_book', '', 'constructor', 'List_books'].map((called) => {
    // Without a book every tool that needs one refuses; the name is what counts here.
    try { return { called, name: parseMcpArguments(called, {}).name }; }
    catch (error) { return { called, error: (error as Error).message }; }
  });
  files.push({ path: folder + 'names.json', report: { names: names.length }, text: '{\n"cases": ' + lines(names) + '\n}\n' });
  const samples = (Object.keys(mcpOutputSchemas) as McpToolName[]).flatMap((tool) => results(mcpOutputSchemas[tool]).map((result) => ({ tool, result })));
  files.push({ path: folder + 'results.json', report: { results: samples.length }, text: '{\n"cases": ' + lines(samples) + '\n}\n' });
  return files;
}
