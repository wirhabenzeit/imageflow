import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const exported = (file: string) => [...readFileSync(file, 'utf8').matchAll(/^export (?:const|function) (\w+)/gm)].map(([, name]) => name);

// The viewer runs src/ with its own origins in place of the app's (viewer/desktop-shim.ts). An origin that src/desktop.ts gains and the shim does not replace is the app's
// in the browser: with `renderTarget` no message reached a render frame, and every book stayed at "Opening…".
test('the viewer replaces every origin and message target of the app', () => {
  const origins = exported('src/desktop.ts').filter((name) => /origin|target/i.test(name));
  assert.ok(origins.includes('renderOrigin') && origins.includes('renderTarget'));
  const replaced = exported('viewer/desktop-shim.ts');
  assert.deepEqual(origins.filter((name) => !replaced.includes(name)), []);
});
