// When the app may show the live sheet in place of its preview (mac/web/sheet/drawn.ts): once the sheet's frame has drawn it.
import assert from 'node:assert/strict';
import test from 'node:test';
import { sheetDrawn } from '../mac/web/sheet/drawn';
import { setOrigins } from '../src/origins';

setOrigins({ editor: 'https://editor', render: 'https://render' });

/** A frame that keeps what it is asked. */
function fakeFrame() {
  const asked: { type: string; port: MessagePort }[] = [];
  const contentWindow = { postMessage: (data: { type: string }, _origin: string, [port]: MessagePort[]) => { asked.push({ type: data.type, port }); } } as unknown as Window;
  return { frame: { contentWindow }, asked };
}
const isOver = async (promise: Promise<void>, ms: number) => Promise.race([promise.then(() => true), new Promise<boolean>((resolve) => { setTimeout(() => resolve(false), ms); })]);

test('the page waits until the frame of the sheet says that it is drawn', async () => {
  const { frame, asked } = fakeFrame();
  const drawn = sheetDrawn(frame, 5_000);
  assert.deepEqual(asked.map(({ type }) => type), ['sheet-drawn']);
  assert.equal(await isOver(drawn, 30), false);
  asked[0].port.postMessage('drawn');
  assert.equal(await isOver(drawn, 1_000), true);
  asked[0].port.close();
});

test('a frame that does not answer holds the editor back only for a while, and none not at all', async () => {
  const { frame, asked } = fakeFrame();
  assert.equal(await isOver(sheetDrawn(frame, 20), 1_000), true);
  asked[0].port.close();
  assert.equal(await isOver(sheetDrawn(null), 1_000), true);
});
