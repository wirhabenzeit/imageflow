// The files of cases, each written to Fixtures/edits/<book>/. A command has one of its own, under its name.
import type { MakeCases } from './cases';
import { batches } from './batches';
import { drag_content } from './drag_content';
import { histories } from './histories';
import { move_spread } from './move_spread';
import { set_parameter } from './set_parameter';
import { swap_content } from './swap_content';
import { switch_layout } from './switch_layout';

export const editFiles: Record<string, MakeCases> = {
  batches,
  histories,
  drag_content,
  move_spread,
  set_parameter,
  swap_content,
  switch_layout,
};
