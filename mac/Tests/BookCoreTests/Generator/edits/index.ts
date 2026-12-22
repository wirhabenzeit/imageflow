// The files of cases, each written to Fixtures/edits/<book>/. A command has one of its own, under its name.
// The groups are those of the Swift commands (mac/CORE-COMMANDS.md): a new command has a line in each of
// the two lists, among those of its group.
import type { MakeCases } from './cases';
import { batches } from './batches';
import { histories } from './histories';
import { sources } from './sources';
// Spreads
import { insert_spread } from './insert_spread';
import { move_spread } from './move_spread';
import { remove_spread } from './remove_spread';
import { switch_layout } from './switch_layout';
// Values
import { select_format } from './select_format';
import { set_parameter } from './set_parameter';
import { set_title } from './set_title';
// Boxes
import { drag_content } from './drag_content';
import { swap_content } from './swap_content';
// Sources

export const editFiles: Record<string, MakeCases> = {
  batches, histories, sources,

  insert_spread,
  move_spread,
  remove_spread,
  switch_layout,

  select_format,
  set_parameter,
  set_title,

  drag_content,
  swap_content,
};
