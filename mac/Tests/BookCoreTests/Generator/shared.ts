// What all generators use: a repeatable random sequence, book files as differences, and templates as the rules see them.
import { cp, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import * as React from 'react';
import * as jsxRuntime from 'react/jsx-runtime';
import { bundleTemplate } from '../../../../desktop/project';
import { parseDocument, photoIndexSchema, projectSchema, unsupportedBookMessage, withBookFormat } from '../../../../src/project';
import type { ProjectFiles } from '../../../../src/project';
import { capabilitiesFor } from '../../../../src/runtime-exports';
import { chooseFormat, normalizeTemplate, runtime, templateInfo, templateSchema } from '../../../../src/template';

// Books, templates and operations are taken apart and mutated as plain data here.
export type Json = any;

/** The same numbers in every run. Each part of the generator starts its own, so that one can grow without the others changing. */
export class Random {
  constructor(private state: number) {}
  next = () => { this.state = (this.state + 0x6d2b79f5) >>> 0; let t = this.state; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  int = (n: number) => Math.floor(this.next() * n);
  pick = <T,>(items: readonly T[]): T => items[this.int(items.length)];
  shuffle = <T,>(items: readonly T[]) => { const a = [...items]; for (let i = a.length - 1; i > 0; i--) { const j = this.int(i + 1); [a[i], a[j]] = [a[j], a[i]]; } return a; };
  some = <T,>(items: readonly T[], n: number) => this.shuffle(items).slice(0, n);
}

/** Where the random sequence of a file starts: a number of its name. */
export const seedOf = (name: string) => [...name].reduce((hash, c) => (Math.imul(hash, 31) + c.charCodeAt(0)) >>> 0, 7);
/** A file of cases, and what to say about it. */
export type Fixture = { name: string; text: string; report: Json };

/** A manifest as the app writes it. */
export const pretty = (value: unknown) => JSON.stringify(value, null, 2) + '\n';
export const clone = <T,>(value: T): T => structuredClone(value);

/** A file as changes of a base file: `[first line, count]` copies lines of it, a string is a line of its own; null is the base itself. */
export type Delta = (string | [number, number])[];
export class LineBase {
  readonly lines: string[];
  private index = new Map<string, number>();
  constructor(readonly text: string) {
    this.lines = text.split('\n');
    for (let i = this.lines.length - 1; i >= 0; i--) this.index.set(this.gram(this.lines, i), i);
  }
  private gram = (lines: string[], i: number) => lines.slice(i, i + 4).join('\n');
  delta(text: string): Delta | null {
    if (text === this.text) return null;
    const target = text.split('\n'), out: Delta = [];
    let at = 0;
    for (let t = 0; t < target.length;) {
      const start = target[t] === this.lines[at] ? at : this.index.get(this.gram(target, t));
      if (start === undefined) { out.push(target[t++]); continue; }
      let n = 0;
      while (t + n < target.length && start + n < this.lines.length && target[t + n] === this.lines[start + n]) n++;
      const last = out.at(-1);
      if (Array.isArray(last) && last[0] + last[1] === start) last[1] += n; else out.push([start, n]);
      t += n;
      at = start + n;
    }
    if (this.apply(out) !== text) throw new Error('A stored change does not give the text back.');
    return out;
  }
  apply = (delta: Delta | null) => delta ? delta.flatMap((d) => typeof d === 'string' ? [d] : this.lines.slice(d[0], d[0] + d[1])).join('\n') : this.text;
}

/** A book to make cases of: its two files as they are on disk, and what its template declares. */
export type Book = { name: string; project: string; photos: string; template: Json };

/** What `openProject` does with the two files. */
export function loadFiles(project: string, photos: string): ProjectFiles {
  const photoIndex = parseDocument(photoIndexSchema, JSON.parse(photos), 'photos.json');
  const value = JSON.parse(project);
  const unsupported = unsupportedBookMessage(value);
  if (unsupported) throw new Error(unsupported);
  return { project: withBookFormat(parseDocument(projectSchema, value, 'project.json'), photoIndex), photoIndex };
}

/** What a template declares when another of its formats is chosen: `templateInfo(chooseFormat(…))`, from the declarations
 * alone. One it does not have leaves the default, which `template` has to be read for. */
export const inFormat = (template: Json, id: string | undefined): Json => id === undefined || id === template.formatId || !Object.hasOwn(template.formats, id) ? template
  : { ...template, formatId: id, format: { ...template.printFormats[id], structure: template.structures[id] } };

/** `templateInfo` of a template folder, in the format the book chose. The template is compiled in a copy. */
export async function readTemplate(folder: string, format: string | undefined): Promise<Json> {
  const scratch = await realpath(await mkdtemp(join(tmpdir(), 'book-core-goldens-')));
  try {
    await cp(folder, join(scratch, 'template'), { recursive: true, verbatimSymlinks: true });
    const compiled = join(scratch, 'template-status.mjs');
    await writeFile(compiled, (await bundleTemplate(scratch)).files.get('template.js')!);
    Object.assign(globalThis, { ImageFlowRuntime: { ...runtime, capabilities: capabilitiesFor({ without: ['picker-components'] }) }, ImageFlowReact: React, ImageFlowJSX: jsxRuntime });
    const loaded = await import(pathToFileURL(compiled).href);
    const declared = templateSchema.parse(normalizeTemplate(loaded.default)), choose = (id?: string): Json => JSON.parse(JSON.stringify(templateInfo(chooseFormat(declared, id))));
    const template = choose(format);
    for (const id of Object.keys(template.formats)) if (pretty(inFormat(template, id)) !== pretty(choose(id))) throw new Error('Format ' + id + ' is not derived as the template does it.');
    return template;
  } finally { await rm(scratch, { recursive: true, force: true }); }
}
export async function readBook(name: string, folder: string): Promise<Book> {
  const project = await readFile(join(folder, 'project.json'), 'utf8'), photos = await readFile(join(folder, 'photos.json'), 'utf8');
  return { name, project, photos, template: await readTemplate(join(folder, 'template'), JSON.parse(project).format) };
}

/** An object as JSON with every item of the named lists on a line of its own, so that a change of one case is a change of one line. */
export const byLine = (value: Json, lists: string[]) => '{\n' + Object.entries(value).map(([key, item]) => JSON.stringify(key) + ': '
  + (lists.includes(key) ? '[\n' + (item as Json[]).map((one) => JSON.stringify(one)).join(',\n') + '\n]' : JSON.stringify(item))).join(',\n') + '\n}\n';

/** Makes up the bytes the rules take from `crypto` for new IDs and item keys. */
export function repeatable(byte: () => number) {
  const fill = (bytes: Uint8Array) => { for (let i = 0; i < bytes.length; i++) bytes[i] = byte(); return bytes; };
  const uuid = () => { const h = Array.from(fill(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join(''); return [h.slice(0, 8), h.slice(8, 12), '4' + h.slice(13, 16), ((parseInt(h[16], 16) & 3) | 8).toString(16) + h.slice(17, 20), h.slice(20)].join('-'); };
  Object.defineProperty(globalThis.crypto, 'getRandomValues', { value: fill, configurable: true });
  Object.defineProperty(globalThis.crypto, 'randomUUID', { value: uuid, configurable: true });
}
