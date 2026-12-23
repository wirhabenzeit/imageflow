import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { esbuildBuild } from '../desktop/esbuild-idle';
import { readDependencyManifest, rebuildDependencies, templateImports, templatePackages } from '../desktop/dependencies';
import { bundleTemplate } from '../desktop/project';
import { checkTemplateTypes } from '../desktop/typecheck';
import { nightly } from './nightly';

// npm dependencies of templates (ADR 0006): an explicit rebuild saves them into template/vendor/, and books use only
// that saved bundle, for rendering and type checking alike.

const template = `import { defineTemplate } from 'imageflow';
import tiny, { double } from 'tiny-lib';
import 'tiny-lib/tiny.css';
import untyped from 'untyped-lib';
export const value: number = double(tiny) + untyped.answer;
export default defineTemplate({ id: 'deps', version: '1', contract: 1, spreads: {} } as never);
`;

async function writePackages(root: string, version = '1.0.0', factor = 2) {
  const modules = join(root, 'node_modules');
  await mkdir(join(modules, 'tiny-lib'), { recursive: true });
  await writeFile(join(modules, 'tiny-lib/package.json'), JSON.stringify({ name: 'tiny-lib', version, type: 'module', main: 'index.js', types: 'index.d.ts' }));
  await writeFile(join(modules, 'tiny-lib/index.js'), `import { useState } from 'react';\nexport const hook = useState;\nexport const double = (n) => n * ${factor};\nexport default 21;\n`);
  await writeFile(join(modules, 'tiny-lib/index.d.ts'), `import type { Helper } from './helper';\nexport declare const double: Helper;\ndeclare const value: number;\nexport default value;\n`);
  await writeFile(join(modules, 'tiny-lib/helper.d.ts'), 'export type Helper = (n: number) => number;\n');
  await writeFile(join(modules, 'tiny-lib/tiny.css'), '.tiny { color: rgb(1, 2, 3); }\n.icon { background: url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27/%3E"); }\n');
  await writeFile(join(modules, 'tiny-lib/LICENSE'), 'MIT License, tiny-lib authors\n');
  await mkdir(join(modules, 'untyped-lib'), { recursive: true });
  await writeFile(join(modules, 'untyped-lib/package.json'), JSON.stringify({ name: 'untyped-lib', version: '0.3.0', main: 'index.js', license: 'ISC' }));
  await writeFile(join(modules, 'untyped-lib/index.js'), 'module.exports = { answer: 42 };\n');
}

async function fixture(t: TestContext) {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-deps-')));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const root = join(folder, 'template');
  await mkdir(root, { recursive: true });
  await writeFile(join(root, 'index.tsx'), template);
  await writeFile(join(root, 'package.json'), JSON.stringify({ dependencies: { 'tiny-lib': '1.0.0', 'untyped-lib': '0.3.0' } }));
  await writeFile(join(root, 'package-lock.json'), '{"lockfileVersion":3,"v":1}');
  await writeFile(join(root, 'tsconfig.json'), JSON.stringify({ compilerOptions: { strict: true, paths: { imageflow: ['./types/imageflow.d.ts'] } } }));
  await writePackages(root);
  return { folder, root };
}

test('the rebuild saves bundled modules, CSS, versions, licences and declarations, and books use only that bundle', async (t) => {
  const { folder, root } = await fixture(t);
  assert.deepEqual(await templateImports(root), ['tiny-lib', 'tiny-lib/tiny.css', 'untyped-lib']);
  // Before a rebuild, installed packages are not used.
  await assert.rejects(bundleTemplate(folder), /tiny-lib, which is not in its saved dependency bundle/);

  const manifest = await rebuildDependencies(root, join(root, 'node_modules'));
  assert.ok(manifest);
  assert.deepEqual(manifest.packages, { 'tiny-lib': '1.0.0', 'untyped-lib': '0.3.0' });
  assert.deepEqual(manifest.modules['tiny-lib'].exports, ['default', 'double', 'hook']);
  assert.ok(manifest.modules['tiny-lib/tiny.css'].css);
  assert.deepEqual(manifest.untyped, ['untyped-lib']);
  assert.equal(manifest.licenses['tiny-lib'], 'LICENSES/tiny-lib.txt');
  assert.equal(manifest.licenses['untyped-lib'], 'ISC');
  assert.deepEqual(await templatePackages(root), [{ name: 'tiny-lib', version: '1.0.0', license: '' }, { name: 'untyped-lib', version: '0.3.0', license: 'ISC' }]);
  assert.match(await readFile(join(root, 'vendor/LICENSES/tiny-lib.txt'), 'utf8'), /tiny-lib authors/);
  assert.match(await readFile(join(root, 'vendor/.gitignore'), 'utf8'), /^!\*$/m, 'ignore rules above must not drop vendored files');
  assert.equal(await readFile(join(root, 'vendor/types/packages/tiny-lib/helper.d.ts'), 'utf8'), 'export type Helper = (n: number) => number;\n');
  const tsconfig = JSON.parse(await readFile(join(root, 'tsconfig.json'), 'utf8'));
  assert.deepEqual(tsconfig.compilerOptions.paths['*'], ['./vendor/types/packages/*', './vendor/types/packages/@types/*']);
  assert.equal(tsconfig.compilerOptions.paths.imageflow[0], './types/imageflow.d.ts');
  assert.deepEqual(tsconfig.exclude, ['node_modules', 'vendor']);

  const bundled = async () => {
    const assets = await bundleTemplate(folder);
    return { js: Buffer.from(assets.files.get('template.js')!).toString(), css: Buffer.from(assets.files.get('template.css') ?? []).toString(), assets };
  };
  const first = await bundled();
  // React comes from the host, with its hooks; the dependency's code and CSS are inside the template bundle.
  assert.match(first.js, /globalThis\.ImageFlowReact/);
  assert.match(first.js, /\* 2;/);
  assert.match(first.css, /\.tiny \{\s*color: #010203;/);
  assert.match(first.css, /url\("?data:image\/svg\+xml/, 'inline images in vendored CSS stay inline');
  assert.equal(first.assets.warnings?.length, 1, 'untyped dependencies are reported');

  // Changed installed packages do not change the book until the next rebuild; the check warns instead.
  await writePackages(root, '1.1.0', 3);
  await writeFile(join(root, 'package-lock.json'), '{"lockfileVersion":3,"v":2}');
  const stale = await bundled();
  assert.match(stale.js, /\* 2;/);
  assert.match(stale.assets.warnings![0], /package-lock\.json changed/);
  // Nor does removing them.
  await rm(join(root, 'node_modules'), { recursive: true });
  assert.match((await bundled()).js, /\* 2;/);

  // A template without packages has no vendor folder.
  await writeFile(join(root, 'index.tsx'), `import { defineTemplate } from 'imageflow';\nexport default defineTemplate({ id: 'deps', version: '1', contract: 1, spreads: {} } as never);\n`);
  assert.equal(await rebuildDependencies(root, join(root, 'node_modules')), undefined);
  assert.equal(await readDependencyManifest(root), undefined);
});

test('React and imageflow cannot be bundled, and a rebuild needs installed packages', async (t) => {
  const { root } = await fixture(t);
  await writeFile(join(root, 'index.tsx'), `import { createRoot } from 'react-dom/client';\nexport const root = createRoot;\n`);
  await assert.rejects(rebuildDependencies(root, join(root, 'node_modules')), /ImageFlow provides React and imageflow/);
  await writeFile(join(root, 'index.tsx'), template);
  await rm(join(root, 'node_modules'), { recursive: true });
  await assert.rejects(rebuildDependencies(root, join(root, 'node_modules')), /packages are not installed/);
});

test('relative imports cannot reach installed packages or dotfiles, which the hash and copies leave out', async (t) => {
  const { folder, root } = await fixture(t);
  const importing = (path: string) => writeFile(join(root, 'index.tsx'),
    `import { defineTemplate } from 'imageflow';\nimport x from '${path}';\nexport const v = x;\nexport default defineTemplate({ id: 'deps', version: '1', contract: 1, spreads: {} } as never);\n`);
  await importing('./node_modules/tiny-lib/index.js');
  await assert.rejects(bundleTemplate(folder), /is an installed package file\. Import the package by name/);
  await mkdir(join(root, '.hidden'), { recursive: true });
  await writeFile(join(root, '.hidden/data.js'), 'export default 1;\n');
  await importing('./.hidden/data.js');
  await assert.rejects(bundleTemplate(folder), /is inside \.hidden, which templates leave out of their hash and copies/);
  await mkdir(join(root, 'lib'), { recursive: true });
  await writeFile(join(root, 'lib/data.js'), 'export default 1;\n');
  await importing('./lib/data.js');
  await bundleTemplate(folder);
});

// The type check as the app runs it: a worker with the installed authoring declarations.
async function typeChecker(t: TestContext, folder: string) {
  const runtime = join(folder, '..', 'runtime-' + Date.now() + '-' + Math.random().toString(36).slice(2));
  t.after(() => rm(runtime, { recursive: true, force: true }));
  await mkdir(runtime);
  await cp(resolve('authoring'), join(runtime, 'authoring-types'), { recursive: true });
  await cp(resolve('node_modules/@types/react'), join(runtime, 'authoring-types/react-runtime'), { recursive: true });
  await cp(resolve('node_modules/csstype'), join(runtime, 'authoring-types/csstype'), { recursive: true });
  await symlink(resolve('node_modules'), join(runtime, 'node_modules'));
  await esbuildBuild({ entryPoints: ['desktop/typecheck-worker.ts'], outfile: join(runtime, 'typecheck-worker.cjs'),
    bundle: true, platform: 'node', format: 'cjs', packages: 'external', logLevel: 'silent' });
  // Generous: on a loaded or slow machine the compiler alone can take longer than the app's 15 s.
  return () => checkTemplateTypes(folder, new AbortController().signal, runtime, 120_000);
}

test('the type check resolves packages from the saved declarations, without node_modules', async (t) => {
  const { folder, root } = await fixture(t);
  await rebuildDependencies(root, join(root, 'node_modules'));
  await rm(join(root, 'node_modules'), { recursive: true });
  const check = await typeChecker(t, folder);
  assert.deepEqual((await check()).diagnostics, []);
  // A wrong use of a vendored type is reported in template code.
  await writeFile(join(root, 'index.tsx'), template.replace('double(tiny)', "double('tiny')"));
  const result = await check();
  assert.equal(result.diagnostics.length, 1, JSON.stringify(result.diagnostics));
  assert.equal(result.diagnostics[0].location?.path, 'template/index.tsx');
  assert.ok(!result.files.some((path) => path.includes('vendor')));
});

test('declarations exposed only through package exports, subpaths and linked packages type-check without shims', nightly, async (t) => {
  const { folder, root } = await fixture(t);
  const modules = join(root, 'node_modules');
  // Types only through `exports`, as @tanstack/charts and react-map-gl ship them: no top-level `types`, and a subpath
  // whose declarations the root entry never reaches.
  await mkdir(join(modules, '@scope/charts/dist'), { recursive: true });
  await writeFile(join(modules, '@scope/charts/package.json'), JSON.stringify({ name: '@scope/charts', version: '2.0.0', type: 'module',
    exports: { '.': { types: './dist/index.d.ts', import: './dist/index.js' }, './scales/linear': { types: './dist/linear.d.ts', import: './dist/linear.js' } } }));
  await writeFile(join(modules, '@scope/charts/dist/index.js'), 'export const chart = (n) => String(n);\n');
  await writeFile(join(modules, '@scope/charts/dist/index.d.ts'), 'export declare const chart: (n: number) => string;\n');
  await writeFile(join(modules, '@scope/charts/dist/linear.js'), 'export const linear = (n) => n;\n');
  await writeFile(join(modules, '@scope/charts/dist/linear.d.ts'), "import type { Scale } from './scale';\nexport declare const linear: Scale;\n");
  await writeFile(join(modules, '@scope/charts/dist/scale.d.ts'), 'export type Scale = (n: number) => number;\n');
  // A file: dependency installed as a link to a folder outside node_modules.
  const linked = join(folder, 'bridge');
  await mkdir(join(linked, 'lib'), { recursive: true });
  await writeFile(join(linked, 'package.json'), JSON.stringify({ name: 'bridge', version: '0.1.0', type: 'module',
    exports: { '.': { types: './lib/index.d.ts', default: './lib/index.js' } } }));
  await writeFile(join(linked, 'lib/index.js'), 'export const bridge = (s) => s.length;\n');
  await writeFile(join(linked, 'lib/index.d.ts'), 'export declare const bridge: (s: string) => number;\n');
  await symlink(linked, join(modules, 'bridge'));
  const source = `import { defineTemplate } from 'imageflow';
import { chart } from '@scope/charts';
import { linear } from '@scope/charts/scales/linear';
import { bridge } from 'bridge';
export const label: string = chart(linear(bridge('abc')));
export default defineTemplate({ id: 'deps', version: '1', contract: 1, spreads: {} } as never);
`;
  await writeFile(join(root, 'index.tsx'), source);
  const manifest = await rebuildDependencies(root, join(root, 'node_modules'));
  assert.ok(manifest);
  assert.deepEqual(manifest.untyped, []);
  assert.deepEqual(manifest.types, {
    '@scope/charts': 'types/packages/@scope/charts/dist/index.d.ts',
    '@scope/charts/scales/linear': 'types/packages/@scope/charts/dist/linear.d.ts',
    bridge: 'types/packages/bridge/lib/index.d.ts',
  });
  const tsconfig = JSON.parse(await readFile(join(root, 'tsconfig.json'), 'utf8'));
  assert.deepEqual(tsconfig.compilerOptions.paths['@scope/charts/scales/linear'], ['./vendor/types/packages/@scope/charts/dist/linear.d.ts']);
  await rm(modules, { recursive: true });
  await rm(linked, { recursive: true });
  const check = await typeChecker(t, folder);
  assert.deepEqual((await check()).diagnostics, []);
  await writeFile(join(root, 'index.tsx'), source.replace("bridge('abc')", 'bridge(3)'));
  const result = await check();
  assert.equal(result.diagnostics.length, 1, JSON.stringify(result.diagnostics));
  assert.equal(result.diagnostics[0].location?.path, 'template/index.tsx');
});

test('code editors keep the SDK’s mappings and reach type-only package subpaths after a rebuild', async (t) => {
  const { folder, root } = await fixture(t);
  const modules = join(root, 'node_modules');
  // A package whose subpath is imported only by another package's declarations, as react-map-gl/mapbox is.
  await mkdir(join(modules, '@scope/maps/dist'), { recursive: true });
  await writeFile(join(modules, '@scope/maps/package.json'), JSON.stringify({ name: '@scope/maps', version: '1.0.0', type: 'module',
    exports: { '.': { types: './dist/index.d.ts', import: './dist/index.js' }, './mapbox': { types: './dist/mapbox.d.ts', import: './dist/mapbox.js' }, './*': './dist/*' } }));
  await writeFile(join(modules, '@scope/maps/dist/index.d.ts'), 'export declare const version: string;\n');
  await writeFile(join(modules, '@scope/maps/dist/mapbox.d.ts'), 'export type MapRef = { zoom: number };\n');
  const linked = join(folder, 'editor');
  await mkdir(linked, { recursive: true });
  await writeFile(join(linked, 'package.json'), JSON.stringify({ name: 'editor', version: '0.1.0', type: 'module', exports: { '.': { types: './index.d.ts', default: './index.js' } } }));
  await writeFile(join(linked, 'index.js'), 'export const zoomOf = (map) => map.zoom;\n');
  await writeFile(join(linked, 'index.d.ts'), "import type { MapRef } from '@scope/maps/mapbox';\nexport declare const zoomOf: (map: MapRef) => number;\n");
  await symlink(linked, join(modules, 'editor'));
  await writeFile(join(root, 'index.tsx'), "import { zoomOf } from 'editor';\nexport const zoom = zoomOf({ zoom: 2 });\n");
  // The generated SDK config the template extends, with host mappings and files relative to itself.
  await mkdir(join(root, '.imageflow-sdk'), { recursive: true });
  await writeFile(join(root, '.imageflow-sdk', 'tsconfig.json'), JSON.stringify({ compilerOptions: { paths: {
    imageflow: ['./imageflow.d.ts'], react: ['./react.d.ts'], '*': ['./*', '../vendor/types/packages/*'] } }, files: ['./assets.d.ts'] }));
  await writeFile(join(root, 'tsconfig.json'), JSON.stringify({ extends: './.imageflow-sdk/tsconfig.json' }));
  await rebuildDependencies(root, modules);
  const tsconfig = JSON.parse(await readFile(join(root, 'tsconfig.json'), 'utf8'));
  const paths = tsconfig.compilerOptions.paths;
  assert.deepEqual(paths.imageflow, ['./.imageflow-sdk/imageflow.d.ts'], 'host mappings of the extended config stay');
  assert.deepEqual(paths.react, ['./.imageflow-sdk/react.d.ts']);
  assert.deepEqual(paths['@scope/maps/mapbox'], ['./vendor/types/packages/@scope/maps/dist/mapbox.d.ts'], 'type-only subpaths resolve in editors');
  assert.deepEqual(paths['*'], ['./.imageflow-sdk/*', './vendor/types/packages/*', './vendor/types/packages/@types/*']);
  assert.deepEqual(tsconfig.files, ['./.imageflow-sdk/assets.d.ts'], 'files of the extended config stay');
  // A second rebuild leaves the result unchanged.
  await rebuildDependencies(root, modules);
  assert.deepEqual(JSON.parse(await readFile(join(root, 'tsconfig.json'), 'utf8')), tsconfig);
});

test('a linked package in template/packages bundles and type-checks from its TypeScript source, without a build', nightly, async (t) => {
  const { folder, root } = await fixture(t);
  const linked = join(root, 'packages/geo');
  await mkdir(join(linked, 'src'), { recursive: true });
  await writeFile(join(linked, 'package.json'), JSON.stringify({ name: 'geo', version: '1.0.0', type: 'module', main: 'src/index.ts', types: 'src/index.ts' }));
  await writeFile(join(linked, 'src/index.ts'), "import { scale } from './scale';\nexport const project = (n: number): string => String(scale(n));\n");
  await writeFile(join(linked, 'src/scale.ts'), 'export const scale = (n: number): number => n * 3;\n');
  await writeFile(join(root, 'package.json'), JSON.stringify({ dependencies: { geo: 'file:packages/geo' } }));
  const modules = join(root, 'node_modules');
  await symlink(linked, join(modules, 'geo'));
  const source = `import { defineTemplate } from 'imageflow';
import { project } from 'geo';
export const label: string = project(2);
export default defineTemplate({ id: 'deps', version: '1', contract: 1, spreads: {} } as never);
`;
  await writeFile(join(root, 'index.tsx'), source);
  const manifest = await rebuildDependencies(root, modules);
  assert.ok(manifest);
  assert.deepEqual(manifest.untyped, []);
  assert.deepEqual(manifest.types, { geo: 'types/packages/geo/src/index.ts' });
  assert.match(await readFile(join(root, 'vendor', manifest.modules.geo.js!), 'utf8'), /\*\s*3/);
  await rm(modules, { recursive: true });
  const check = await typeChecker(t, folder);
  assert.deepEqual((await check()).diagnostics, []);
  await writeFile(join(root, 'index.tsx'), source.replace('project(2)', "project('2')"));
  const result = await check();
  assert.equal(result.diagnostics.length, 1, JSON.stringify(result.diagnostics));
  assert.equal(result.diagnostics[0].location?.path, 'template/index.tsx');
});

test('a linked package whose entry was never built fails the rebuild with what to do', async (t) => {
  const { root } = await fixture(t);
  const linked = join(root, 'packages/geo');
  await mkdir(join(linked, 'src'), { recursive: true });
  await writeFile(join(linked, 'package.json'), JSON.stringify({ name: 'geo', version: '1.0.0', main: 'dist/index.js', types: 'dist/index.d.ts' }));
  await writeFile(join(linked, 'src/index.ts'), 'export const project = 1;\n');
  await writeFile(join(root, 'package.json'), JSON.stringify({ dependencies: { geo: 'file:packages/geo' } }));
  await symlink(linked, join(root, 'node_modules/geo'));
  await writeFile(join(root, 'index.tsx'), "import { project } from 'geo';\nexport const value = project;\n");
  await assert.rejects(rebuildDependencies(root, join(root, 'node_modules')),
    /geo \(packages\/geo\) names dist\/index\.js, which does not exist\. Rebuilds do not run package scripts/);
});
