import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import ts from 'typescript';
import { esbuildBuild, esbuildContext, esbuildIdleMs, esbuildTransform } from '../desktop/esbuild-idle';

// esbuild keeps a child process for the session; desktop/esbuild-idle.ts stops it when nothing has used it for a while
// and every later call must transparently start it again.

type Child = { pid: number; ppid: number; comm: string };

function esbuildChildren(): Child[] {
  const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,comm='], { encoding: 'utf8' }).split('\n');
  const children: Child[] = [];
  for (const row of rows) {
    const match = /^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(row);
    if (!match) continue;
    const child = { pid: Number(match[1]), ppid: Number(match[2]), comm: match[3] };
    if (child.ppid === process.pid && /esbuild/i.test(child.comm)) children.push(child);
  }
  return children;
}

async function waitFor(description: string, predicate: () => boolean, timeoutMs = 10_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  assert.fail('Timed out waiting for ' + description);
}

function idle(t: TestContext, ms?: string) {
  const previous = process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  if (ms === undefined) delete process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  else process.env.IMAGEFLOW_ESBUILD_IDLE_MS = ms;
  t.after(() => {
    if (previous === undefined) delete process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
    else process.env.IMAGEFLOW_ESBUILD_IDLE_MS = previous;
  });
}

function hasRuntimeEsbuildImport(file: string, source: string): boolean {
  const parsed = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, false);
  let found = false;
  const isEsbuild = (node: ts.Expression | undefined) => !!node && ts.isStringLiteralLike(node) && node.text === 'esbuild';
  const visit = (node: ts.Node) => {
    if (found) return;
    if (ts.isImportDeclaration(node) && isEsbuild(node.moduleSpecifier)) {
      const clause = node.importClause;
      if (!clause) { found = true; return; }
      if (!clause.isTypeOnly) {
        if (clause.name) { found = true; return; }
        const bindings = clause.namedBindings;
        if (bindings && (ts.isNamespaceImport(bindings) || bindings.elements.some((element) => !element.isTypeOnly))) {
          found = true;
          return;
        }
      }
    } else if (ts.isExportDeclaration(node) && isEsbuild(node.moduleSpecifier) && !node.isTypeOnly) {
      const clause = node.exportClause;
      if (!clause || ts.isNamespaceExport(clause) || clause.elements.some((element) => !element.isTypeOnly)) {
        found = true;
        return;
      }
    } else if (ts.isImportEqualsDeclaration(node) && !node.isTypeOnly &&
      ts.isExternalModuleReference(node.moduleReference) && isEsbuild(node.moduleReference.expression)) {
      found = true;
      return;
    } else if (ts.isCallExpression(node) && isEsbuild(node.arguments[0]) &&
      (node.expression.kind === ts.SyntaxKind.ImportKeyword || (ts.isIdentifier(node.expression) && node.expression.text === 'require'))) {
      found = true;
      return;
    }
    ts.forEachChild(node, visit);
  };
  visit(parsed);
  return found;
}

test('the idle delay defaults to 30 s and reads IMAGEFLOW_ESBUILD_IDLE_MS', (t) => {
  idle(t);
  assert.equal(esbuildIdleMs(), 30_000);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = '75';
  assert.equal(esbuildIdleMs(), 75);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = '0';
  assert.equal(esbuildIdleMs(), 0);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = 'not-a-number';
  assert.equal(esbuildIdleMs(), 30_000);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = '-10';
  assert.equal(esbuildIdleMs(), 30_000);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = 'off';
  assert.equal(esbuildIdleMs(), Number.POSITIVE_INFINITY);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = 'Infinity';
  assert.equal(esbuildIdleMs(), Number.POSITIVE_INFINITY);
  process.env.IMAGEFLOW_ESBUILD_IDLE_MS = '999999999999';
  assert.equal(esbuildIdleMs(), 2_147_483_647);
});

test('every runtime esbuild import in desktop/ goes through desktop/esbuild-idle.ts', async () => {
  const root = join(process.cwd(), 'desktop');
  const entries = await readdir(root, { recursive: true, withFileTypes: true });
  const direct: string[] = [];
  for (const entry of entries) {
    if (!entry.isFile() || !/\.[cm]?[jt]sx?$/.test(entry.name) || entry.name.endsWith('.d.ts') || entry.name.endsWith('.d.mts')) continue;
    const full = join(entry.parentPath, entry.name);
    const rel = relative(root, full).split('\\').join('/');
    if (rel === 'esbuild-idle.ts') continue;
    const source = await readFile(full, 'utf8');
    if (!source.includes('esbuild')) continue;
    if (hasRuntimeEsbuildImport(full, source)) direct.push('desktop/' + rel);
  }
  assert.deepEqual(direct, [], 'desktop/ files must use desktop/esbuild-idle.ts so the idle timer tracks every build');
});

test('esbuild stops after idling and restarts for the next call', async (t) => {
  idle(t, '60');
  const first = await esbuildBuild({
    stdin: { contents: 'export const value: number = 1;', loader: 'ts' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(first.outputFiles[0].text, /var value = 1/);
  assert.ok(esbuildChildren().length > 0, 'esbuild service should be running after a build');
  await waitFor('the idle esbuild service to exit', () => esbuildChildren().length === 0);

  const second = await esbuildBuild({
    stdin: { contents: 'export const value: number = 2;', loader: 'ts' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(second.outputFiles[0].text, /var value = 2/);
  assert.ok(esbuildChildren().length > 0, 'a build after stop should restart the service');
  await waitFor('the restarted esbuild service to exit', () => esbuildChildren().length === 0);

  const transformed = await esbuildTransform('const answer: number = 42', { loader: 'ts', logLevel: 'silent' });
  assert.match(transformed.code, /const answer = 42/);
  await waitFor('the esbuild service to exit after transform', () => esbuildChildren().length === 0);
});

test('the idle timer never stops esbuild during a build', async (t) => {
  idle(t, '60');
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-esbuild-idle-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const entry = join(folder, 'slow.js');
  await writeFile(entry, 'export const slow = true;');
  let markEntered!: () => void;
  const entered = new Promise<void>((resolve) => { markEntered = resolve; });
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  t.after(() => release());
  const slow = esbuildBuild({
    entryPoints: [entry], write: false, bundle: true, logLevel: 'silent',
    plugins: [{ name: 'slow', setup(builder) {
      builder.onLoad({ filter: /slow\.js$/ }, async () => {
        markEntered();
        await gate;
        return { contents: 'export const slow = true;', loader: 'js' };
      });
    } }],
  });
  await entered;
  const quick = await esbuildBuild({
    stdin: { contents: 'export const quick = true;', loader: 'js' }, write: false, bundle: true, logLevel: 'silent',
  });
  assert.match(quick.outputFiles[0].text, /var quick = true/);
  // The quick build finished but the slow one is still held in flight: more than the idle delay passes before it ends.
  await new Promise((resolve) => setTimeout(resolve, 150));
  assert.ok(esbuildChildren().length > 0, 'esbuild must stay up while a build is in flight');
  release();
  const result = await slow;
  assert.match(result.outputFiles[0].text, /var slow = true/);
  await waitFor('the idle esbuild service to exit after the slow build', () => esbuildChildren().length === 0);
});

test('a live context keeps esbuild up until it is disposed', async (t) => {
  idle(t, '60');
  const context = await esbuildContext({
    stdin: { contents: 'export const value = 1;', loader: 'js' }, write: false, bundle: true, logLevel: 'silent',
  });
  t.after(() => context.dispose());
  await new Promise((resolve) => setTimeout(resolve, 150));
  assert.ok(esbuildChildren().length > 0, 'esbuild must stay up while a context exists');
  const rebuilt = await context.rebuild();
  assert.match(rebuilt.outputFiles[0].text, /var value = 1/);
  // Concurrent dispose() calls share the same in-flight disposal promise rather than returning early.
  const firstDispose = context.dispose();
  const secondDispose = context.dispose();
  assert.equal(secondDispose, firstDispose);
  await Promise.all([firstDispose, secondDispose]);
  await waitFor('esbuild to exit after its context was disposed', () => esbuildChildren().length === 0);
});
