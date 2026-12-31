import assert from 'node:assert/strict';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

type Target = { name: string; path: string; exclude: string[]; uses: string[] };
// By URL: bundled into this file it would see itself as the entry point and build.
const { portableTargets, undeclaredImports } = await import(pathToFileURL(resolve('mac/check-ios.mjs')).href) as {
  portableTargets(manifest: unknown): Target[]; undeclaredImports(code: string, target: Pick<Target, 'name' | 'uses'>, modules: string[]): string[];
};

/** As `swift package dump-package` prints it. */
const manifest = (portable: string[], dependencies: Record<string, object[]>) => ({
  products: [{ name: 'ImageFlowModules', targets: Object.keys(dependencies) }, { name: 'ImageFlowPortable', targets: portable }],
  targets: Object.entries(dependencies).map(([name, needs]) => ({ name, path: 'Sources/' + name, exclude: [], dependencies: needs })),
});
const on = (name: string) => ({ byName: [name, null] });

test('the portable modules are those of the product, and need nothing outside it', () => {
  assert.deepEqual(portableTargets(manifest(['Book', 'Document'], { Book: [], Document: [on('Book')], MacViews: [on('Book')] })).map(({ name, uses }) => [name, uses]), [['Book', []], ['Document', ['Book']]]);
  assert.throws(() => portableTargets(manifest(['Book', 'Document'], { Book: [], Document: [on('Book'), on('LegacyImport')], LegacyImport: [] })), /Document needs LegacyImport, which is not in the product/);
  assert.throws(() => portableTargets(manifest(['Book'], { Book: [{ product: ['Sparkle', 'Sparkle', null, null] }] })), /Book needs the package Sparkle/);
  assert.throws(() => portableTargets({ products: [], targets: [] }), /no product ImageFlowPortable/);
});

test('an import that the target does not declare is found, also where only the Mac compiles it', () => {
  const target = { name: 'Document', uses: ['Book'] }, modules = ['Book', 'Document', 'LegacyImport', 'MacViews'];
  const found = (code: string) => undeclaredImports(code, target, modules);
  assert.deepEqual(found('import Foundation\nimport Book\nimport struct Book.Place\n// import MacViews\nlet text = "import MacViews"\n'), []);
  assert.deepEqual(found('#if os(macOS)\n  import LegacyImport\n#endif\n@_exported import MacViews\n'), ['LegacyImport', 'MacViews']);
  assert.deepEqual(found('@testable package import class MacViews.Pane'), ['MacViews']);
});
