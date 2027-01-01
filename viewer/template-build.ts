import * as React from 'react';
import { runtimeExports } from '../src/runtime-exports';
import type { build, Loader } from 'esbuild-wasm';

/*
 * The app's template compiler (mac/Sources/TemplateCompiler) in the browser, with esbuild-wasm, for a book without a compiled template beside it (template-bundle.ts): one that an app before
 * 1.2 synced last. The same entry, host modules, vendored dependencies (template/vendor/manifest.json) and rules for relative imports, reading the template's files from memory (the book's
 * synced content blobs) instead of the disk. Picture scopes are left out.
 */

// esbuild-wasm is served with the viewer (package.json pins it to the app's esbuild), not from a CDN: this page holds
// the iCloud session, so it loads no third-party code but Apple's CloudKit JS. It compiles in a worker of its own,
// which is stopped right after each build so the 14 MB Go WASM runtime does not stay resident while a book is viewed
// (especially tight under iOS Safari's Jetsam memory limits).
let queue: Promise<unknown> = Promise.resolve();
function serialize<T>(run: () => Promise<T>): Promise<T> {
  const next = queue.then(run, run);
  queue = next.catch(() => {});
  return next;
}

export const assetTypes: Record<string, string> = {
  '.js': 'text/javascript', '.css': 'text/css', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
  '.png': 'image/png', '.svg': 'image/svg+xml', '.webp': 'image/webp',
  '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf', '.otf': 'font/otf',
};
const extname = (path: string) => /\.[^./]+$/.exec(path)?.[0].toLowerCase() ?? '';
const basename = (path: string) => path.slice(path.lastIndexOf('/') + 1);
const dirname = (path: string) => path.slice(0, path.lastIndexOf('/') + 1);
const isBare = (path: string) => !path.startsWith('./') && !path.startsWith('../') && !path.startsWith('/') && !/^[a-z]+:/i.test(path);

const reactNames = Object.keys(React).filter((name) => /^[A-Za-z_$][\w$]*$/.test(name) && name !== 'default');
const hostModules = new Map([
  ['imageflow', 'export const { ' + runtimeExports.join(', ') + ' } = globalThis.ImageFlowRuntime;'],
  ['react', 'export default globalThis.ImageFlowReact; export const { ' + reactNames.join(', ') + ' } = globalThis.ImageFlowReact;'],
  ['react/jsx-runtime', 'export const { jsx, jsxs, Fragment } = globalThis.ImageFlowJSX;'],
]);
function scopedRuntime(file: string) {
  const others = runtimeExports.filter((name) => name !== 'RenderedImage');
  return 'export const { ' + others.join(', ') + ' } = globalThis.ImageFlowRuntime;\n' +
    'const placed = globalThis.ImageFlowRuntime.RenderedImage;\n' +
    'export const RenderedImage = (props) => globalThis.ImageFlowReact.createElement(placed, { ...props, pictureModule: ' + JSON.stringify(file) + ' });\n';
}

type Manifest = { modules: Record<string, { js?: string; css?: string; exports: string[] }> };
function vendoredModule(manifest: Manifest | undefined, specifier: string) {
  const entry = manifest?.modules[specifier];
  if (!entry) return undefined;
  const at = (path: string) => JSON.stringify('./vendor/' + path);
  const lines: string[] = [];
  if (entry.css) lines.push('import ' + at(entry.css) + ';');
  if (entry.js) {
    lines.push('export * from ' + at(entry.js) + ';');
    if (entry.exports.includes('default')) lines.push('export { default } from ' + at(entry.js) + ';');
  }
  return lines.join('\n') + '\n';
}

/** Joins a relative import to the folder it is made from, inside template/; undefined when it leaves template/. */
function join(folder: string, path: string) {
  const parts = (folder + path).split('/');
  const out: string[] = [];
  for (const part of parts) {
    if (part === '' || part === '.') continue;
    if (part === '..') { if (!out.length) return undefined; out.pop(); } else out.push(part);
  }
  return out.join('/');
}
const probes = ['', '.tsx', '.ts', '.jsx', '.js', '.mjs', '.json', '.css', '/index.tsx', '/index.ts', '/index.jsx', '/index.js'];
const loaders: Record<string, Loader> = { '.tsx': 'tsx', '.ts': 'ts', '.jsx': 'jsx', '.js': 'js', '.mjs': 'js', '.css': 'css', '.json': 'json' };

export type BuiltTemplate = { files: Map<string, Uint8Array>; urls: Record<string, string>; warnings: string[];
  /** How long it took; of one that came compiled there is nothing to say. */
  ms?: number };

/** Bundles a template from its files, keyed by their path inside template/ (`index.tsx`, `assets/…`, `vendor/…`), with the `build` of any esbuild. */
export async function bundleTemplate(run: typeof build, sources: Map<string, Uint8Array>): Promise<BuiltTemplate> {
  if (!sources.has('index.tsx')) throw new Error('The template has no index.tsx.');
  const manifestBytes = sources.get('vendor/manifest.json');
  const manifest: Manifest | undefined = manifestBytes ? JSON.parse(new TextDecoder().decode(manifestBytes)) : undefined;
  const assetLoader = Object.fromEntries(Object.keys(assetTypes).filter((ext) => ext !== '.js' && ext !== '.css').map((ext): [string, Loader] => [ext, 'file']));
  const result = await run({
    entryPoints: ['index.tsx'],
    outfile: '/out/template.js',
    assetNames: 'asset-[name]-[hash]',
    metafile: true,
    bundle: true,
    write: false,
    format: 'esm',
    jsx: 'automatic',
    tsconfigRaw: {},
    loader: assetLoader,
    logLevel: 'silent',
    plugins: [{
      name: 'book-template',
      setup(builder: any) {
        builder.onResolve({ filter: /.*/ }, (args: any) => {
          if (args.kind === 'entry-point') return { path: '/index.tsx', namespace: 'template' };
          if (args.path === 'imageflow' && args.namespace === 'template') return { path: 'scoped:' + args.importer.slice(1), namespace: 'host' };
          if (hostModules.has(args.path)) return { path: args.path, namespace: 'host' };
          if (isBare(args.path)) {
            if (vendoredModule(manifest, args.path) === undefined) return { errors: [{ text: `The template imports ${args.path}, which is not in its saved dependency bundle.` }] };
            return { path: args.path, namespace: 'vendor' };
          }
          if (args.kind === 'url-token' && args.path.startsWith('data:')) return { path: args.path, external: true };
          if (!args.path.startsWith('./') && !args.path.startsWith('../')) return { errors: [{ text: 'Use a relative template import instead of ' + args.path + '.' }] };
          // Vendored modules import relative to template/ itself.
          const from = args.namespace === 'template' ? dirname(args.importer.slice(1)) : '';
          const joined = join(from, args.path);
          if (joined === undefined) return { errors: [{ text: args.path + ' points outside template/.' }] };
          const found = probes.map((probe) => joined + probe).find((path) => sources.has(path));
          if (!found) return { errors: [{ text: `Could not resolve ${args.path} from ${args.importer}.` }] };
          return { path: '/' + found, namespace: 'template' };
        });
        builder.onLoad({ filter: /.*/, namespace: 'host' }, (args: any) => ({
          contents: args.path.startsWith('scoped:') ? scopedRuntime(args.path.slice('scoped:'.length)) : hostModules.get(args.path),
        }));
        builder.onLoad({ filter: /.*/, namespace: 'vendor' }, (args: any) => ({ contents: vendoredModule(manifest, args.path), loader: 'js', resolveDir: '/' }));
        builder.onLoad({ filter: /.*/, namespace: 'template' }, (args: any) => {
          const path = args.path.slice(1);
          const ext = extname(path);
          return { contents: sources.get(path), loader: loaders[ext] ?? (assetTypes[ext] ? 'file' : 'text') };
        });
      },
    }],
  });
  const files = new Map<string, Uint8Array>(result.outputFiles!.map((file) => [basename(file.path), file.contents]));
  const urls: Record<string, string> = {};
  for (const [out, output] of Object.entries(result.metafile!.outputs)) {
    const inputs = Object.keys(output.inputs);
    const input = inputs[0]?.replace(/^template:\//, '');
    if (inputs.length === 1 && input?.startsWith('assets/') && basename(out).startsWith('asset-')) urls[input] = basename(out);
  }
  // Every file in assets/, also those no import names (`asset('…')` reads them by path), as bundleTemplate adds them.
  for (const [path, bytes] of sources) {
    if (!path.startsWith('assets/') || urls[path] || !assetTypes[extname(path)]) continue;
    const name = 'asset-extra-' + Object.keys(urls).length + extname(path);
    files.set(name, bytes);
    urls[path] = name;
  }
  return { files, urls, warnings: result.warnings.map((warning: any) => warning.text) };
}

/** The same in this page. */
export function buildTemplate(sources: Map<string, Uint8Array>): Promise<BuiltTemplate> {
  return serialize(async () => {
    const started = performance.now(), esbuild = await import('esbuild-wasm'), { default: wasmURL } = await import('esbuild-wasm/esbuild.wasm?url');
    await esbuild.initialize({ wasmURL });
    try { return { ...await bundleTemplate(esbuild.build, sources), ms: Math.round(performance.now() - started) }; }
    finally { await esbuild.stop().catch(() => {}); }
  });
}
