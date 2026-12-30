import assert from 'node:assert/strict';
import test from 'node:test';
import { renderOrigin } from '../src/desktop';
import type { RenderProject } from '../src/project';
import { canReuseRender } from '../src/revision-reuse';

function book(overrides: Partial<RenderProject> = {}): RenderProject {
  return {
    mode: 'edit',
    project: { schemaVersion: 1, title: 'Test', template: { id: 'starter', version: '1' }, format: 'book', params: {}, spreads: [], texts: {}, files: {} },
    photos: {}, texts: {}, files: {},
    network: ['https://tiles.example', 'https://fonts.example'],
    template: { script: renderOrigin + '/render/' + 'c'.repeat(64) + '/template/template.js', hash: 'c'.repeat(64), assets: {} },
    ...overrides,
  } as RenderProject;
}

test('canReuseRender keeps frames for ordinary edits and resets on template, permission, format or mode changes', () => {
  const first = book();
  const next = book({ project: { ...first.project, spreads: [] } });
  assert.equal(canReuseRender(first, next), true, 'ordinary project edits reuse the frame');
  assert.equal(canReuseRender(first, book({ network: [...first.network!].reverse() })), true, 'permission order does not matter');

  assert.equal(canReuseRender(first, book({ template: { ...first.template, hash: 'd'.repeat(64) } })), false, 'template bundle changes');
  assert.equal(canReuseRender(first, book({ template: { script: first.template.script, assets: { 'assets/a.png': '/x' } } })), false,
    'an unhashed template bundle compares its descriptor');
  assert.equal(canReuseRender(first, book({ network: [...first.network!, 'https://other.example'] })), false, 'permissions change');
  assert.equal(canReuseRender(first, book({ project: { ...first.project, format: 'other' } })), false, 'print format changes');
  assert.equal(canReuseRender(first, book({ project: { ...first.project, template: { id: 'other', version: '1' } } })), false, 'book template changes');
  assert.equal(canReuseRender(first, book({ mode: 'export' })), false, 'exports never reuse an editor frame');
  assert.equal(canReuseRender(undefined, next), false);
});
