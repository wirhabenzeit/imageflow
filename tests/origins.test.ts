import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setAppOrigins } from '../mac/web/app-origins';
import { editorOrigin, isRenderOrigin, renderOrigin, renderTarget, setOrigins } from '../src/origins';

test('a page reaches the render frames of its host, and says so when it has none', () => {
  assert.throws(renderOrigin, /did not say where its render frames are/);
  assert.throws(() => setAppOrigins({ protocol: 'https:', hostname: 'example.org' }), /serves no page/);

  setAppOrigins({ protocol: 'https:', hostname: 'editor' });
  assert.deepEqual([editorOrigin(), renderOrigin(), renderTarget()], ['https://editor', 'https://render', 'https://render']);
  assert.deepEqual([isRenderOrigin('https://render'), isRenderOrigin('https://editor'), isRenderOrigin('null')], [true, false, false]);

  // In WebKit the frames' origin is no page's.
  setAppOrigins({ protocol: 'imageflow-render:', hostname: 'render' });
  assert.deepEqual([editorOrigin(), renderTarget()], ['imageflow-editor://editor', '*']);
  assert.deepEqual([isRenderOrigin('null'), isRenderOrigin('imageflow-render://render')], [true, false]);

  setOrigins({ editor: 'https://view.example', render: 'https://render.example' });
  assert.deepEqual([editorOrigin(), renderTarget()], ['https://view.example', 'https://render.example']);
});
