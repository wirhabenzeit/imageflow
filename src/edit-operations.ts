// What an editor asks an app to change in a book.
import type { PageSide } from './project';

/** An operation of mac/Sources/Agents/CommandSchemas.swift. */
export type EditOperation = { op: string } & Record<string, unknown>;
/** A caption typed for the photo of a box, over the caption `before`: the host says what it changes (`saveCaption` of src/page-protocol.ts). */
export type CaptionRequest = { photo: string; caption: string; before: string; spread: string; page?: PageSide; layout: string; box: string;
  /** Typed for the photo itself, as in the caption field: saved whatever the box holds by then. */
  ofPhoto?: boolean };
/** An edit as an editor says it to a caller that asks an app for it: as operations, or as the caption that was typed. */
export type EditOperations = EditOperation[] | { caption: CaptionRequest };
