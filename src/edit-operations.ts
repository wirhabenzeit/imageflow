// What an editor asks the app to change in a book.
import type { AppAsks } from './page-protocol';
import type { PageSide } from './project';

/** An operation with its fields (`editOperation` of src/page-protocol.ts). */
export type EditOperation = AppAsks['requestEdit']['params']['operations'][number];
export type OperationName = EditOperation['op'];
/** An operation on a box that does not say which one: who asks for it knows (`boxEdit` of mac/web/sheet/actions.ts). */
type Unplaced<T> = T extends { box: string } ? Omit<T, 'spread' | 'cover' | 'page' | 'box'> : never;
export type OperationOnBox = Unplaced<EditOperation>;
/** A caption typed for the photo of a box, over the caption `before`: the app says what it changes (`saveCaption` of src/page-protocol.ts). */
export type CaptionRequest = { photo: string; caption: string; before: string; spread: string; page?: PageSide; layout: string; box: string };
/** The backup of what was typed for an edit, which the app forgets once the book has the edit. */
export type TypedDraft = NonNullable<AppAsks['requestEdit']['params']['draft']>;
/** An edit as an editor says it: as operations, or as the caption that was typed. */
export type EditOperations = EditOperation[] | { caption: CaptionRequest };
