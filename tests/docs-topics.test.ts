import assert from 'node:assert/strict';
import { readdir, readFile, stat } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
// @ts-expect-error The docs generator is a plain ES module script without declarations.
import { docsOutputs, readTopics, skillFolder, without } from '../scripts/docs-topics.mjs';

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

test('agents are told of the features the Mac app has', async () => {
  const swift = await readFile(resolve('mac/Sources/BookPages/PageBook.swift'), 'utf8');
  assert.deepEqual(without, JSON.parse(swift.match(/private static let without = (\[.*\])/)![1]), 'PageBook.without and scripts/docs-topics.mjs name the same surfaces');
});

test('every topic links only to topics and examples that exist', async () => {
  const topics = await readTopics(resolve('.')) as Topic[];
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
  for (const { id } of await readTopics(resolve('.')) as Topic[]) assert.ok(skill.includes('(references/' + id + '.md)'), 'SKILL.md does not link ' + id);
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

test('validation.md documents every finding code that Book check has words for', async () => {
  const validation = await readFile(resolve('docs/template-api/validation.md'), 'utf8');
  const source = 'mac/Sources/BookCheck/CheckRows.swift';
  const rows = await readFile(resolve(source), 'utf8');
  const start = rows.indexOf('static let texts:');
  const end = rows.indexOf('static let states:');
  assert.ok(start >= 0 && end > start, 'Could not locate the finding code table in ' + source);
  const table = rows.slice(start, end);
  const legacyAliases = new Set(['photo-decode', 'font-load']);
  const codes = [...table.matchAll(/^\s+"([a-z0-9-]+)": CheckText\(/gm)].map(([, code]) => code).filter((code) => !legacyAliases.has(code));
  assert.ok(codes.length > 40, 'Expected the finding codes in ' + source + ', found ' + codes.length);
  for (const code of codes) {
    assert.ok(validation.includes('`' + code + '`'), 'docs/template-api/validation.md is missing finding code ' + code);
  }
});
