// What the document service knows about a book's template: its declarations and the names it gives the sheets. The
// compiled template.js is code from whoever made the book, so this process never evaluates it (#538). It runs in a
// hidden frame of a browser (pages.ts: the app's, or Playwright's), in the render app the editor's own frames use
// (src/render.tsx, `view=declarations`), and only plain data comes back, which is checked here like any other input from
// the book.
//
// The frame's page is not served by any server: every request it makes is answered below, from the built app and this
// one book, and all others are refused. It holds no session secret and reaches nothing of the service.
import { randomUUID } from 'node:crypto';
import { stat } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { z } from 'zod';
import { assetTypes, renderData } from '../../desktop/project';
import type { OpenProject } from '../../desktop/project';
import { renderPolicy } from '../../desktop/csp';
import { coverFormatSchema } from '../../src/cover';
import { barSchema, controlsSchema } from '../../src/controls';
import { formatSchema } from '../../src/format';
import { parameterSchema } from '../../src/parameters';
import { identifier } from '../../src/project';
import type { TemplateInfo } from '../../src/desktop';
import { TemplateTimeout } from './pages';
import type { DeclarationFrames, DeclarationsFrame, FrameResponse } from './pages';

export type TemplateReader = {
  /** The declarations of the book's template for the book's format. */
  info(book: OpenProject): Promise<TemplateInfo>;
  /** Those for its default format, whatever format the book chose, and which one that is as the template itself says. */
  defaults(book: OpenProject): Promise<Declared>;
  /** The names the layouts give the book's sheets (`title`), by spread ID. */
  titles(book: OpenProject): Promise<Record<string, string>>;
  close(): Promise<void>;
};

export type Declared = { info: TemplateInfo; defaultFormatId: string };

/** The template itself does not load: the message is the frame's, and loading the same book again would repeat it. */
class TemplateError extends Error {}

// Whether a failure is the template's own (it would not load, or kept its frame busy) and so will repeat for this
// book; any other failure, a renderer that did not start or went away, says nothing about the book.
export function templateFault(error: unknown) {
  return error instanceof TemplateError || error instanceof TemplateTimeout;
}

// src/main.tsx starts the render app on this host name. Nothing resolves it: the frame's requests are answered here.
const origin = 'https://render';
// Electron's production render-frame policy, with nothing to allow: declarations need no network.
const policy = renderPolicy("default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:", []) +
  "; frame-ancestors 'none'; base-uri 'self'; form-action 'none'";

export const maxReply = 8 * 1024 * 1024;
const name = z.string();
const parameters = z.record(identifier, parameterSchema);
const controls = { controls: controlsSchema, bar: barSchema };
const element = z.looseObject({ label: name, parameters, ...controls,
  editor: z.looseObject({ label: name.optional(), parameters: z.array(identifier), spread: z.array(identifier).optional(),
    presentation: z.enum(['dialog', 'inline']) }).optional() });
const box = z.looseObject({ type: z.enum(['photo', 'markdown', 'photoSet']), label: name, parameters, ...controls,
  flowOrder: z.number().optional(), composition: identifier.optional(), min: z.number().optional(), max: z.number().optional() });
const layout = { label: name, parameters, controls: controlsSchema, boxes: z.record(identifier, box), elements: z.record(identifier, element) };
const options = z.record(z.string(), name);

// The shape of TemplateInfo (src/desktop.ts) as the service, the editor code it shares and the app read it. Unknown
// fields pass, as a later template API adds some.
const infoSchema = z.looseObject({
  id: identifier, version: name, label: name.optional(), description: name.optional(), preview: name.optional(),
  basedOn: z.looseObject({ id: identifier, version: name }).optional(),
  parameters, controls: controlsSchema,
  spreads: z.record(identifier, z.looseObject({ ...layout, span: z.enum(['spread', 'page']), sides: z.array(z.enum(['left', 'right'])).optional(),
    declaresAnchors: z.boolean().optional(), declaresCredits: z.boolean().optional(), family: identifier.optional(),
    variant: z.record(identifier, z.union([z.string(), z.number(), z.boolean()])).optional() })),
  coverLayouts: z.record(identifier, z.looseObject({ ...layout, formats: z.array(identifier).optional() })).optional(),
  coverFormats: z.record(identifier, coverFormatSchema).optional(),
  editors: z.record(identifier, z.looseObject({ label: name.optional(), parameters: z.array(identifier),
    presentation: z.enum(['dialog', 'inline']).optional() })).optional(),
  layoutFamilies: z.record(identifier, z.looseObject({ label: name, picker: z.looseObject({ label: name.optional(), component: z.literal(true).optional(),
    choice: z.looseObject({ tag: identifier, options }).optional(),
    choices: z.array(z.looseObject({ tag: identifier, label: name, options })).optional() }).optional() })).optional(),
  openingSpreads: z.array(z.looseObject({})).optional(),
  // These become part of a Content-Security-Policy header: the declaration's own rule for them (templateSchema).
  network: z.array(z.string().regex(/^https:\/\/(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+(:\d{1,5})?$/)).max(20).optional(),
  format: formatSchema, formatId: identifier, formats: z.record(identifier, name),
  structures: z.record(identifier, z.looseObject({})).optional(),
  printFormats: z.record(identifier, formatSchema).optional(),
});

const replySchema = z.union([
  z.strictObject({ error: z.string(), issue: z.looseObject({ path: z.string(), message: z.string() }).optional() }),
  z.strictObject({ info: z.unknown(), defaultFormatId: identifier }),
]);
const titlesSchema = z.record(z.string(), z.string());

function parse(json: string): unknown {
  if (json.length > maxReply) throw new Error('The template reported more than the service reads.');
  return JSON.parse(json, (key, value) => {
    if (key === '__proto__') throw new Error('The template reported an invalid name.');
    return value;
  });
}

/** The declarations a frame reported, or the error it reported instead. The value itself is returned, not zod's copy,
 *  so nothing of it is reordered or dropped. */
export function readDeclarations(json: string): Declared {
  const reply = replySchema.parse(parse(json));
  if ('error' in reply) {
    // A template this app cannot run says what is wrong without saying where; the app names the place too.
    const { error, issue } = reply;
    throw new TemplateError(issue?.path && issue.message === error ? 'Template → ' + issue.path.split('.').join(' → ') + ': ' + error : error);
  }
  const checked = infoSchema.safeParse(reply.info);
  if (!checked.success) {
    const [issue] = checked.error.issues;
    throw new TemplateError('Template' + (issue.path.length ? ' → ' + issue.path.map(String).join(' → ') : '') + ': ' + issue.message);
  }
  return { info: reply.info as TemplateInfo, defaultFormatId: reply.defaultFormatId };
}

/** The sheet names a frame reported, for the sheets the book has. */
export function readTitles(json: string, book: OpenProject): Record<string, string> {
  const titles = titlesSchema.parse(parse(json));
  return Object.fromEntries(book.project.spreads.filter(({ id }) => Object.hasOwn(titles, id))
    .map(({ id }) => [id, titles[id].slice(0, 1000)]));
}

type Frame = { id: string; page: DeclarationsFrame; declared: Declared;
  /** The book the page was last sent whole; undefined when what it holds is not known. */
  whole?: OpenProject };

const alike = (a: unknown, b: unknown) => a === b || (!!a && typeof a === 'object' && JSON.stringify(a) === JSON.stringify(b));
const alikeEach = (a: Record<string, unknown> = {}, b: Record<string, unknown> = {}) => {
  if (a === b) return true;
  const keys = Object.keys(a), others = Object.keys(b);
  return keys.length === others.length && keys.every((key, index) => key === others[index] && alike(a[key], b[key]));
};
// What `renderData` hands over of a photo besides its URL, which in one frame depends on its ID alone.
const photoFields = ['width', 'height', 'caption', 'title', 'credit', 'altText', 'captured', 'location', 'camera'] as const;
/** Whether two books of one template differ, as a frame is told of them, in their projects alone. Order counts: a
 *  template sees it. */
function onlyProjectDiffers(a: OpenProject, b: OpenProject) {
  if (a.photos.size !== b.photos.size || !alikeEach(a.texts, b.texts) || !alikeEach(a.files, b.files) || !alikeEach(a.sources, b.sources)) return false;
  const others = b.photos.entries();
  for (const [id, photo] of a.photos) {
    const [otherID, other] = others.next().value!;
    if (id !== otherID || (photo !== other && !photoFields.every((field) => alike(photo[field], other[field])))) return false;
  }
  return true;
}

export function createTemplateReader({ frames: browser, dist }: { frames: Pick<DeclarationFrames, 'openDeclarations'>; dist: string }): TemplateReader {
  // Frames kept for the sheet names of later revisions, least recently used first, by template hash and format.
  const frames = new Map<string, Promise<Frame>>();
  const maxFrames = 3;
  // The declarations by the same key, which outlive their frame, and by loaded book, which also holds a template's
  // own failure: every question about that book would otherwise load it again.
  const infos = new Map<string, Promise<Declared>>();
  const byBook = new WeakMap<OpenProject, Promise<Declared>>();
  // The same books without the format they chose.
  const unchosen = new WeakMap<OpenProject, OpenProject>();
  // Without a template hash nothing keys these to the content, and a reloaded book's changed template must not be
  // answered from an earlier one.
  const keyOf = (book: OpenProject) => book.templateHash === undefined ? undefined : book.templateHash + '\0' + (book.project.format ?? '');

  async function open(book: OpenProject): Promise<Frame> {
    if (!book.assets.files.has('template.js')) throw new TemplateError('The template has no compiled template.js.');
    const id = randomUUID();
    const serve = async (url: URL): Promise<FrameResponse | undefined> => {
      const answer = (type: string, headers: Record<string, string> = {}) =>
        ({ status: 200, headers: { 'content-type': type, 'x-content-type-options': 'nosniff', ...headers } });
      const reply = (body: Buffer | string, type: string) => ({ ...answer(type), body: Buffer.from(body) });
      // The built app's files are named, not read: whoever hosts the frame reads them.
      const file = async (path: string, type: string, headers?: Record<string, string>) =>
        await stat(path).then((found) => found.isFile(), () => false) ? { ...answer(type, headers), path } : undefined;
      if (url.origin !== origin) return undefined;
      if (url.pathname === '/render/' + id) {
        return await file(join(dist, 'index.html'), 'text/html; charset=utf-8', { 'content-security-policy': policy });
      }
      const asset = /^\/assets\/([A-Za-z0-9_-][A-Za-z0-9._-]*)$/.exec(url.pathname);
      if (asset) {
        return await file(join(dist, 'assets', asset[1]),
          assetTypes[extname(asset[1]).toLowerCase()] ?? (asset[1].endsWith('.js') ? 'text/javascript' : 'text/css'));
      }
      if (url.pathname === '/render/' + id + '/data') {
        return reply(JSON.stringify(renderData(book, id, 'edit', [], origin)), 'application/json; charset=utf-8');
      }
      const template = /^\/render\/([^/]+)\/template\/(.+)$/.exec(url.pathname);
      if (!template || (template[1] !== id && template[1] !== book.templateHash)) return undefined;
      let path: string;
      try { path = decodeURIComponent(template[2]); } catch { return undefined; }
      const bytes = book.assets.files.get(path);
      return bytes && reply(Buffer.from(bytes), assetTypes[extname(path).toLowerCase()] ?? 'application/octet-stream');
    };
    const page = await browser.openDeclarations(origin + '/render/' + id + '?view=declarations', serve);
    try {
      return { id, page, declared: readDeclarations(page.declarations) };
    } catch (error) {
      await page.close();
      throw error;
    }
  }

  /** The kept frame of a book's template and format, loading it if needed. */
  function frame(key: string, book: OpenProject): Promise<Frame> {
    let found = frames.get(key);
    frames.delete(key);
    if (!found) {
      found = open(book);
      found.catch(() => { if (frames.get(key) === found) frames.delete(key); });
    }
    frames.set(key, found);
    for (const [oldest, evicted] of frames) {
      if (frames.size <= maxFrames) break;
      frames.delete(oldest);
      void evicted.then(({ page }) => page.close(), () => {});
    }
    return found;
  }

  /** Runs `use` on a frame of the book's template: the kept one, or for a book without a template hash one of its own. */
  async function withFrame<T>(book: OpenProject, use: (frame: Frame) => Promise<T>): Promise<T> {
    const key = keyOf(book);
    if (key === undefined) {
      const own = await open(book);
      try { return await use(own); } finally { await own.page.close(); }
    }
    const kept = frame(key, book);
    const found = await kept;
    try {
      return await use(found);
    } catch (error) {
      // A title function that throws leaves the frame as it was; one that hung or crashed it does not.
      if (!found.page.alive() && frames.get(key) === kept) frames.delete(key);
      throw error;
    }
  }

  /** `keep`: the sheets of books in this format will be named too, so the page stays open for that. */
  function declarations(book: OpenProject, keep: boolean): Promise<Declared> {
    let known = byBook.get(book);
    if (!known) {
      const key = keyOf(book);
      known = key === undefined ? undefined : infos.get(key);
      if (!known) {
        const loading = keep ? withFrame(book, async ({ declared }) => declared)
          : open(book).then(async ({ page, declared }) => { await page.close(); return declared; });
        known = loading;
        if (key !== undefined) {
          infos.set(key, loading);
          loading.catch(() => { if (infos.get(key) === loading) infos.delete(key); });
        }
      }
      byBook.set(book, known);
      // A renderer that did not start says nothing about the book: the next question tries again. One that the
      // template kept busy would make every question about this book wait again.
      known.catch((error) => { if (!templateFault(error)) byBook.delete(book); });
    }
    return known;
  }

  return {
    async info(book) { return (await declarations(book, true)).info; },
    async defaults(book) {
      if (book.project.format === undefined) return await declarations(book, true);
      let plain = unchosen.get(book);
      if (!plain) {
        const { format: _format, ...project } = book.project;
        unchosen.set(book, plain = { ...book, project });
      }
      return await declarations(plain, false);
    },
    titles(book) {
      return withFrame(book, async (frame) => {
        // An edit changes the project; the photos, which are most of a large book, stay in the page. Noted before the page
        // answers: it takes its questions in order.
        const { whole } = frame;
        const known = !!whole && onlyProjectDiffers(whole, book);
        if (!known) frame.whole = book;
        try {
          return readTitles(await frame.page.titles(known ? { project: book.project } : renderData(book, frame.id, 'edit', [], origin)), book);
        } catch (error) {
          frame.whole = undefined;
          throw error;
        }
      });
    },
    async close() {
      const kept = [...frames.values()];
      frames.clear();
      await Promise.all(kept.map((frame) => frame.then(({ page }) => page.close(), () => {})));
    },
  };
}
