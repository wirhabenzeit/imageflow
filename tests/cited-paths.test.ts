import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { test } from 'node:test';

// A comment may point to the rule it follows, in another file or a decision record, and not to a file that is gone: then it has to say the rule itself (issue 903).
// `LegacyImport` reads what the Electron app wrote, and names its files.
test('the files that comments in the sources name are there', () => {
  const filesIn = (folder: string) => readdirSync(folder, { recursive: true, encoding: 'utf8' }).map((path) => join(folder, path)).filter((path) => !/node_modules|(^|\/)dist\//.test(path));
  const folders = ['src', 'mac', 'viewer', 'scripts', 'tests', 'docs', 'sample', 'skills', 'spikes'], known = new Set(['src', 'viewer', 'mac/web', 'scripts'].flatMap(filesIn).map((path) => basename(path)));
  // TypeScript's own, and that of each template.
  known.add('lib.d.ts').add('index.tsx');
  const cited = new RegExp(`(?<![\\w/.@-])((?:desktop|${folders.join('|')})/(?:[\\w.+-]+/)*[\\w.+-]+\\.\\w+|[\\w-]+\\.tsx?)(?!\\w)`, 'g');
  const missing = ['src', 'viewer', 'mac/web', 'scripts', 'mac/Sources'].flatMap(filesIn).filter((file) => /\.(swift|tsx?|m?js|css)$/.test(file) && !file.includes('LegacyImport')).flatMap((file) =>
    readFileSync(file, 'utf8').split('\n').flatMap((line, index) => [...(/(?:\/\/|\/\*|^\s*\*).*/.exec(line)?.[0] ?? '').matchAll(cited)].map(([, path]) => path)
      .filter((path) => path.includes('/') ? !existsSync(path) : !known.has(path)).map((path) => `${file}:${index + 1}: ${path}`)));
  assert.deepEqual(missing, [], 'Say the rule in the comment, or name a file that exists.');
});
