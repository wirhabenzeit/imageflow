// The files of cases, each written to Fixtures/edits/<book>/. A command has one of its own, under its name.
// The groups are those of the Swift commands (mac/CORE-COMMANDS.md): a new command has a line in each of
// the two lists, among those of its group.
import type { MakeCases } from './cases';
import { batches } from './batches';
import { histories } from './histories';
import { sources } from './sources';
// Spreads
import { clear_page } from './clear_page';
import { duplicate_spread } from './duplicate_spread';
import { insert_page_pair } from './insert_page_pair';
import { insert_spread } from './insert_spread';
import { move_spread } from './move_spread';
import { move_spreads } from './move_spreads';
import { remove_spread } from './remove_spread';
import { swap_pages } from './swap_pages';
import { switch_layout } from './switch_layout';
// Values
import { insert_list_item } from './insert_list_item';
import { move_list_item } from './move_list_item';
import { remove_list_item } from './remove_list_item';
import { reset_parameter } from './reset_parameter';
import { select_format } from './select_format';
import { set_import_mode } from './set_import_mode';
import { set_parameter } from './set_parameter';
import { set_title } from './set_title';
import { update_list_item } from './update_list_item';
// Boxes
import { add_set_items } from './add_set_items';
import { assign_source } from './assign_source';
import { box_histories } from './boxes';
import { clear_box } from './clear_box';
import { discard_kept } from './discard_kept';
import { drag_content } from './drag_content';
import { move_set_item } from './move_set_item';
import { place_kept } from './place_kept';
import { remove_set_item } from './remove_set_item';
import { set_crop } from './set_crop';
import { turn_photo } from './turn_photo';
import { swap_content } from './swap_content';
// Sources
import { add_sources } from './add_sources';
import { relocate_sources } from './relocate_sources';
import { remove_sources } from './remove_sources';
import { replace_source } from './replace_source';
import { set_photo_metadata } from './set_photo_metadata';
import { set_text_dialect } from './set_text_dialect';

export const editFiles: Record<string, MakeCases> = {
  batches, histories, sources,

  clear_page,
  duplicate_spread,
  insert_page_pair,
  insert_spread,
  move_spread,
  move_spreads,
  remove_spread,
  swap_pages,
  switch_layout,

  insert_list_item,
  move_list_item,
  remove_list_item,
  reset_parameter,
  select_format,
  set_import_mode,
  set_parameter,
  set_title,
  update_list_item,

  add_set_items,
  assign_source,
  box_histories,
  clear_box,
  discard_kept,
  drag_content,
  move_set_item,
  place_kept,
  remove_set_item,
  set_crop,
  turn_photo,
  swap_content,

  add_sources,
  relocate_sources,
  remove_sources,
  replace_source,
  set_photo_metadata,
  set_text_dialect,
};

/** The files of the book `lists` (lists.ts), which is for these commands alone. */
export const listFiles: Record<string, MakeCases> = { insert_list_item, move_list_item, remove_list_item, reset_parameter, update_list_item };
