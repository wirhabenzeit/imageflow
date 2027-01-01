import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { build } from 'esbuild';
import { bundleTemplate } from '../viewer/template-build';
import { readBundle, templateHash } from '../viewer/template-bundle';

const fixtures = 'mac/Tests/TemplateCompilerTests/Fixtures/';
const frozen = JSON.parse(readFileSync(fixtures + 'bundles.json', 'utf8')) as Record<string, { templateHash: string; files: Record<string, string>; urls: Record<string, string> }>;
function sourcesOf(book: string) {
  const folder = join(book, 'template'), files = readdirSync(folder, { recursive: true, withFileTypes: true }).filter((entry) => entry.isFile()).map((entry) => join(entry.parentPath, entry.name));
  return new Map<string, Uint8Array>(files.map((file) => [file.slice(folder.length + 1).replaceAll('\\', '/'), readFileSync(file)]));
}

test('the viewer names a compiled template as the app does', async () => {
  for (const [book, { templateHash: expected }] of Object.entries(frozen)) {
    const sources = sourcesOf(book);
    assert.equal(await templateHash(sources), expected, book);
    sources.set('.DS_Store', Buffer.from('x')).set('node_modules/a.js', Buffer.from('x'));
    assert.equal(await templateHash(sources), expected, 'what a template does not consist of');
    sources.delete('index.tsx');
    assert.equal(await templateHash(sources), undefined);
  }
});

test('only a whole bundle of the template that is asked for is taken', async () => {
  const script = Buffer.from('export default 1; // ä'), map = Buffer.from('{}'), hash = 'a'.repeat(64);
  const encoded = (files: [string, Buffer][], more: object = {}) => {
    const about = { templateHash: hash, compiler: 'b'.repeat(64), files: files.map(([name, { length }]) => ({ name, size: length })), urls: { 'assets/a.png': 'asset-a.png' }, pictureScopes: {}, warnings: ['W'], ...more };
    const body = Buffer.concat([Buffer.from(JSON.stringify(about) + '\n'), ...files.map(([, bytes]) => bytes)]);
    return Buffer.concat([Buffer.from(createHash('sha256').update(body).digest('hex') + '\n'), body]);
  };
  const whole = encoded([['asset-a.png', Buffer.from([10, 0, 10])], ['template.js', script], ['template.js.map', map]]), read = await readBundle(whole, hash);
  assert.deepEqual([...read!.files].map(([name, bytes]) => [name, Buffer.from(bytes)]), [['asset-a.png', Buffer.from([10, 0, 10])], ['template.js', script]]);
  assert.deepEqual([read!.urls, read!.warnings], [{ 'assets/a.png': 'asset-a.png' }, ['W']]);

  assert.equal(await readBundle(whole, 'c'.repeat(64)), undefined, 'of another template');
  assert.equal(await readBundle(whole.subarray(0, -1), hash), undefined, 'cut off');
  assert.equal(await readBundle(encoded([['template.css', script]]), hash), undefined, 'without a script');
  assert.equal(await readBundle(encoded([['template.js', script]], { files: [{ name: 'template.js', size: 999 }] }), hash), undefined, 'of other sizes');
  assert.equal(await readBundle(Buffer.from('nothing'), hash), undefined);
});

// What it compiles itself is for a book without such a bundle: of the same templates the app's bundles are frozen.
test('the viewer compiles the templates that the app\'s compiler is tested with to the same pictures, fonts and code', async () => {
  const sha256 = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');
  // The comments name each module by its path, which the two write differently.
  const plain = (code: string) => code.replace(/^\s*(\/\/|\/\*) \S+( \*\/)?\n/gm, '');
  for (const [book, expected] of Object.entries(frozen)) {
    const { files, urls } = await bundleTemplate(build, sourcesOf(book));
    assert.deepEqual(urls, expected.urls, book);
    const code = ({ 0: name }: [string, unknown]) => name.startsWith('template.');
    assert.deepEqual(Object.fromEntries([...files].filter((file) => !code(file)).map(([name, bytes]) => [name, sha256(bytes)])), Object.fromEntries(Object.entries(expected.files).filter((file) => !code(file))), book);
    if (book.endsWith('/assets')) for (const name of ['template.js', 'template.css']) {
      assert.equal(plain(Buffer.from(files.get(name)!).toString()), plain(readFileSync(fixtures + 'assets/bundle/' + name, 'utf8')), name);
    }
  }
});
