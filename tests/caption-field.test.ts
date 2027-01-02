import assert from 'node:assert/strict';
import { test } from 'node:test';
import { captionSwitch, p, parameterSchema } from '../src/parameters';

const parameters = { frame: p.boolean({ label: 'Frame', default: false }), showCaption: p.boolean({ label: 'Show caption', default: false, shows: 'caption' }) };

test('a box parameter says that it shows the photo’s caption (UI-014)', () => {
  assert.equal(captionSwitch(parameters), 'showCaption');
  assert.equal(captionSwitch({ frame: parameters.frame }), undefined);
  assert.equal(parameterSchema.safeParse(parameters.showCaption).success, true);
  assert.equal(parameterSchema.safeParse({ ...parameters.showCaption, shows: 'weather' }).success, false);
});
