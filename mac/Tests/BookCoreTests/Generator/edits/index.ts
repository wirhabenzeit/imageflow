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
import { insert_list_item } from './insert_list_item';
import { move_list_item } from './move_list_item';
import { remove_list_item } from './remove_list_item';
import { reset_parameter } from './reset_parameter';
import { select_format } from './select_format';
import { set_parameter } from './set_parameter';
import { set_title } from './set_title';
import { update_list_item } from './update_list_item';
// Boxes
import { drag_content } from './drag_content';
import { swap_content } from './swap_content';
// Sources
import { remove_sources } from './remove_sources';
import { replace_source } from './replace_source';
import { set_photo_metadata } from './set_photo_metadata';

export const editFiles: Record<string, MakeCases> = {
  batches, histories, sources,

  insert_spread,
  move_spread,
  remove_spread,
  switch_layout,

  insert_list_item,
  move_list_item,
  remove_list_item,
  reset_parameter,
  select_format,
  set_parameter,
  set_title,
  update_list_item,

  drag_content,
  swap_content,

  remove_sources,
  replace_source,
  set_photo_metadata,
};

/** The files of the book `lists` (lists.ts), which is for these commands alone. */
export const listFiles: Record<string, MakeCases> = { insert_list_item, move_list_item, remove_list_item, reset_parameter, update_list_item };
