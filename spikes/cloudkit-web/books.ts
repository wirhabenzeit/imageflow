import { captureFields } from '../../src/photo-metadata';
import { providedFieldNames } from '../../src/asset-facts';
import { sourceLinked, sourcePath } from '../../src/source-locations';
import { readableFileName } from '../../src/source-locator';
import { withBookFormat } from '../../src/project';
import type { PhotoIndex, Project, ProjectFile, RenderProject } from '../../src/project';
import type { ProjectSummary } from '../../src/desktop';
import type { StateBlob } from '../../src/sync-snapshot';
import { assetTypes, buildTemplate } from './template-build';
import { bundledFontCoverage } from './font-coverage';
import { renderAt, viewerAt } from './origins';

/*
 * A synced book made ready for the app's renderer, as `loadProject`, `renderData` and `projectSummary` make an open
 * book ready (desktop/project.ts): the state blob's manifests, its texts and files from content blobs, its template
 * compiled in the page, and its photos drawn from their 1400 px previews. The result goes to the render origin's Cache
 * Storage through the bridge (bridge.ts), and its service worker (public/sw.js) serves it at /render/<id>/, as
 * desktop/main.ts serves imageflow://render/render/<id>/.
 */

export type Store = {
  /** The bytes of records in a book's zone, by record name; missing records are left out. */
  bytes(zone: string, names: string[]): Promise<Map<string, Uint8Array>>;
  log(text: string): void;
};

const decoder = new TextDecoder();
/** What the render origin stores for a book, by the path its service worker serves it at. */
export type Entry = { path: string; body: ArrayBuffer | string; type: string };
const json = (path: string, value: unknown): Entry => ({ path, body: JSON.stringify(value), type: 'application/json' });

/**
 * Whether a network origin a template declares may go into a Content Security Policy: an https origin and nothing
 * more, so a template cannot add sources or directives (`;`, spaces, paths, wildcards).
 */
export function isNetworkOrigin(value: unknown): value is string {
  if (typeof value !== 'string' || !/^https:\/\/[a-z0-9.-]+(:\d{1,5})?$/.test(value)) return false;
  try { return new URL(value).origin === value; } catch { return false; }
}

/** The CloudKit record that holds a photo's preview: kept by the viewer, never sent to the render origin. */
export type PreviewRecord = { zone: string; name: string };

/** `network`: the origins the user allowed this book's template to reach (ADR 0006), none until asked. */
export async function prepareBook(bookId: string, state: StateBlob, store: Store, network: string[] = []) {
  const id = 'book-' + bookId;
  const base = renderAt + '/render/' + id;
  const photoIndex = state.photos as PhotoIndex;
  const project = withBookFormat(state.project as Project, photoIndex);

  // Content blobs: the template's files, the book's own texts and files, and the mirror of linked ones (ADR 0015).
  const content = state.content;
  const wanted = new Set<string>(Object.values(content));
  for (const entry of Object.values(state.mirror ?? {})) wanted.add(entry.digest);
  let t = performance.now();
  const blobs = await store.bytes(bookId, [...wanted].map((digest) => 'content/' + digest));
  store.log(`${blobs.size} of ${wanted.size} content blobs in ${Math.round(performance.now() - t)} ms`);
  const blob = (digest?: string) => digest ? blobs.get('content/' + digest) : undefined;
  const sourceText = (kind: 'markdown' | 'file', id: string, reference: unknown) => {
    const bytes = sourceLinked(reference as never) ? blob(state.mirror?.[`${kind}:${id}`]?.digest) : blob(content[sourcePath(reference as never)]);
    return bytes && decoder.decode(bytes);
  };
  const texts: Record<string, string> = {};
  for (const [textId, reference] of Object.entries(project.texts ?? {})) {
    const text = sourceText('markdown', textId, reference);
    if (text !== undefined) texts[textId] = text;
  }
  const files: Record<string, ProjectFile> = {};
  for (const [fileId, reference] of Object.entries(project.files ?? {})) {
    const path = sourcePath(reference as never);
    const text = sourceText('file', fileId, reference);
    files[fileId] = { name: readableFileName(path), extension: /\.[^./]+$/.exec(path)?.[0].toLowerCase() ?? '', ...(text !== undefined ? { text } : {}) };
  }

  // The template, compiled here.
  const sources = new Map<string, Uint8Array>();
  for (const [path, digest] of Object.entries(content)) {
    const bytes = path.startsWith('template/') ? blob(digest) : undefined;
    if (bytes) sources.set(path.slice('template/'.length), bytes);
  }
  const template = await buildTemplate(sources);
  store.log(`template: ${sources.size} files compiled in ${template.ms} ms to ${template.files.size} files` + (template.warnings.length ? `, warnings: ${template.warnings.join('; ')}` : ''));
  t = performance.now();
  const fonts = await bundledFontCoverage(template.files);
  store.log(`font coverage of ${Object.keys(fonts).length} fonts in ${Math.round(performance.now() - t)} ms`);

  // Photos: those with a preview, laid out by their original's size and capture data (`proxyPhoto`).
  const photos: RenderProject['photos'] = {};
  // The render origin learns a preview's digest (its cache key) and type; which record holds it stays with the viewer.
  const previews: Record<string, { digest: string; type: string }> = {};
  const records: Record<string, PreviewRecord> = {};
  for (const [photoId, entry] of Object.entries(photoIndex)) {
    const fact = state.assetsMeta.assets[photoId];
    const proxy = fact && state.proxies[fact.digest];
    if (!fact || !proxy) continue;
    const metadata = Object.fromEntries(providedFieldNames.flatMap((field) => {
      const value = Object.hasOwn(entry, field) ? (entry as Record<string, unknown>)[field] : fact.provided?.[field];
      return value === undefined ? [] : [[field, value]];
    }));
    const capture = Object.fromEntries(captureFields.flatMap((field) => (fact as Record<string, unknown>)[field] ? [[field, (fact as Record<string, unknown>)[field]]] : []));
    photos[photoId] = { ...metadata, ...capture, width: fact.width, height: fact.height, src: base + '/photo/' + photoId } as RenderProject['photos'][string];
    previews[photoId] = { digest: proxy.sha256, type: proxy.ext === '.png' ? 'image/png' : 'image/jpeg' };
    records[photoId] = { zone: bookId, name: `proxies/${fact.digest}-preview-v1${proxy.ext}` };
  }

  const templateBase = base + '/template/';
  const render: RenderProject = {
    project, mode: 'edit', network, photos, texts, files,
    template: {
      script: templateBase + 'template.js',
      css: template.files.has('template.css') ? templateBase + 'template.css' : undefined,
      assets: Object.fromEntries(Object.entries(template.urls).map(([path, name]) => [path, templateBase + name])),
      ...(template.warnings.length ? { warnings: template.warnings } : {}),
      fonts,
    },
  };
  const entries: Entry[] = [
    json(`/render/${id}/data`, render),
    json(`/render/${id}/photos.json`, previews),
    json(`/render/${id}/network.json`, { origins: network.filter(isNetworkOrigin), viewer: viewerAt }),
    ...[...template.files].map(([name, bytes]) => ({ path: `/render/${id}/template/${name}`,
      body: bytes.slice().buffer, type: assetTypes[/\.[^.]+$/.exec(name)?.[0] ?? ''] ?? 'application/octet-stream' })),
  ];

  const summary: ProjectSummary = {
    id, folder: project.title, project, photoIndex, texts,
    photos: Object.fromEntries(Object.keys(photos).map((photoId) => [photoId, base + '/thumb/' + photoId])),
    photoSizes: Object.fromEntries(Object.entries(photos).map(([photoId, { width, height }]) => [photoId, { width, height }])),
  };
  return { summary, entries, records };
}
