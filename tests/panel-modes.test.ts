import assert from 'node:assert/strict';
import test from 'node:test';
import { draggedMode, panelCommand } from '../src/panels';

test('dragging a panel edge resizes it, then snaps it to compact and hidden towards the window edge', () => {
  // The Sidebar is 220–420 px expanded and 72 px compact.
  assert.deepEqual(draggedMode('left', 300), { mode: 'expanded', size: 300 });
  assert.deepEqual(draggedMode('left', 220), { mode: 'expanded', size: 220 });
  // Short of halfway to the compact rail it holds at its smallest size.
  assert.deepEqual(draggedMode('left', 146), { mode: 'expanded', size: 220 });
  assert.deepEqual(draggedMode('left', 145), { mode: 'compact' });
  assert.deepEqual(draggedMode('left', 36), { mode: 'compact' });
  assert.deepEqual(draggedMode('left', 35), { mode: 'hidden' });
  assert.deepEqual(draggedMode('left', -40), { mode: 'hidden' });
  // The Inspector is 260–520 px expanded and 72 px compact, like the Sidebar.
  assert.deepEqual(draggedMode('right', 166), { mode: 'expanded', size: 260 });
  assert.deepEqual(draggedMode('right', 165), { mode: 'compact' });
  assert.deepEqual(draggedMode('right', 35), { mode: 'hidden' });
  // Pulled out of a hidden edge, it shows compact, then expands.
  assert.deepEqual(draggedMode('bottom', 50), { mode: 'compact' });
  assert.deepEqual(draggedMode('bottom', 121), { mode: 'expanded', size: 170 });
});

test('View menu panel commands name an edge and a mode', () => {
  assert.deepEqual(panelCommand('panel-bottom-compact'), { side: 'bottom', mode: 'compact' });
  assert.equal(panelCommand('panel-top-compact'), undefined);
  assert.deepEqual(panelCommand('panel-right-compact'), { side: 'right', mode: 'compact' });
  assert.equal(panelCommand('toggle-project'), undefined);
});
