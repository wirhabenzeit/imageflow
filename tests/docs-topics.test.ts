import assert from 'node:assert/strict';
import { readdir, readFile, stat } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
// @ts-expect-error The docs generator is a plain ES module script without declarations.
import { docsOutputs, readTopics, skillFolder } from '../scripts/docs-topics.mjs';
import { docTopics } from '../src/doc-topics';

type Topic = { id: string; title: string; summary: string; text: string };

test('generated API page, skill references and skill examples match the topic files', async () => {
  const outputs = await docsOutputs(resolve('.')) as Record<string, string>;
  for (const [path, text] of Object.entries(outputs)) {
    assert.equal(await readFile(resolve(path), 'utf8').catch(() => undefined), text, path + ' differs from its source. Edit the topic files in docs/template-api/ (template-api.md is generated), then run npm run generate:docs.');
  }
  for (const folder of ['references', 'examples']) {
    for (const name of await readdir(resolve(skillFolder, folder))) {
      assert.ok(skillFolder + '/' + folder + '/' + name in outputs, skillFolder + '/' + folder + '/' + name + ' has no source.');
    }
  }
});

test('the MCP topic list is the docs manifest, and every topic links only to topics and examples that exist', async () => {
  const topics = await readTopics(resolve('.')) as Topic[];
  assert.deepEqual(docTopics, topics.map(({ id, title, summary }) => ({ id, title, summary })));
  const ids = new Set(topics.map(({ id }) => id));
  const examples = new Set(await readdir(resolve('docs/examples')));
  for (const { id, text } of topics) {
    for (const [, target] of text.matchAll(/\]\(([^)#\s]+)(?:#[^)]*)?\)/g)) {
      if (/^https?:/.test(target)) continue;
      const topic = target.match(/^([a-z0-9-]+)\.md$/)?.[1];
      const example = target.match(/^\.\.\/examples(?:\/(.+))?$/);
      assert.ok(topic ? ids.has(topic) : example ? !example[1] || examples.has(example[1]) : false, id + ' links to ' + target);
    }
  }
});

test('the skill maps every topic and example to its reference file', async () => {
  const skill = await readFile(resolve(skillFolder, 'SKILL.md'), 'utf8');
  assert.match(skill, /^---\nname: imageflow-templates\ndescription: .{20,1024}\n---\n/);
  for (const { id } of docTopics) assert.ok(skill.includes('(references/' + id + '.md)'), 'SKILL.md does not link ' + id);
  for (const name of await readdir(resolve('docs/examples'))) assert.ok(skill.includes('(examples/' + name + ')'), 'SKILL.md does not link ' + name);
  for (const [, target] of skill.matchAll(/\]\(((?:references|examples)\/[^)]+)\)/g)) {
    await assert.doesNotReject(readFile(resolve(skillFolder, target)), target);
  }
});

// The limits Claude Code gives for scanned skills from MCP servers.
test('the skill fits the size limits of skills served over MCP', async () => {
  const entries = await readdir(resolve(skillFolder), { recursive: true, withFileTypes: true });
  let total = 0;
  for (const entry of entries.filter((entry) => entry.isFile())) {
    const { size } = await stat(join(entry.parentPath, entry.name));
    assert.ok(size <= 100_000, entry.name + ' is ' + size + ' bytes; the limit per file is 100 KB.');
    total += size;
  }
  assert.ok(total <= 400_000, 'The skill is ' + total + ' bytes; the limit is 400 KB.');
});

test('validation.md documents every finding code mapped in issue-groups.ts', async () => {
  const validation = await readFile(resolve('docs/template-api/validation.md'), 'utf8');
  const groups = await readFile(resolve('src/issue-groups.ts'), 'utf8');
  const start = groups.indexOf('const texts:');
  const end = groups.indexOf('const states:');
  assert.ok(start >= 0 && end > start, 'Could not locate the finding code table in src/issue-groups.ts');
  const table = groups.slice(start, end);
  const legacyAliases = new Set(['photo-decode', 'font-load']);
  const codes = [...table.matchAll(/^\s+'([a-z0-9-]+)':/gm)].map(([, code]) => code).filter((code) => !legacyAliases.has(code));
  assert.ok(codes.length > 0, 'Expected at least one finding code in src/issue-groups.ts');
  for (const code of codes) {
    assert.ok(validation.includes('`' + code + '`'), 'docs/template-api/validation.md is missing finding code ' + code);
  }
});
