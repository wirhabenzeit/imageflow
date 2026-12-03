/**
 * What ImageFlow knows about an app that owns files a book links or imports (ADR 0015, The text provider contract): whether a
 * file is one of the app's, which dialect such a text is written in, and how to open it there. One file per app in
 * this folder, registered in ./index.ts. The host asks through that registry and names no app anywhere else.
 */
export interface FileApp {
  /** As `SourceStatus.openIn` and the `open-app` action name it. */
  id: string;
  /** The app's name, as in Open in `label`. */
  label: string;
  /** The dialect a text of this app is written in (src/dialects), stored with the text when it is linked or imported. */
  dialect?: string;
  /** The file extensions the app's files have, in lower case with the dot. A file with another is never asked about. */
  extensions: readonly string[];
  /**
   * Whether a file is one of this app's, such as a note in a vault. For a file the user chose, it may test whether one
   * fixed name exists in the folders above it. It never lists or reads those folders (ADR 0005, revised).
   */
  claims(file: string): Promise<boolean>;
  /** Opens the file in the app. Rejects with what to tell the user. */
  open(file: string): Promise<void>;
}
