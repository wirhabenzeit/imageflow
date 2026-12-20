// Everything the document core (tsconfig.json here) takes from the runtime it is loaded in, beyond the language
// itself. A host that is neither Node nor a browser has to provide exactly these. Adding to this list makes every
// future host more expensive: prefer passing the value in as an argument.

/** Deep copy of plain data. */
declare function structuredClone<T>(value: T): T;

declare var crypto: {
  /** New IDs of spreads, list items and photo sets. */
  randomUUID(): string;
  getRandomValues<T extends Uint8Array>(array: T): T;
  /** The revision of a book and the digests of its content are SHA-256. */
  subtle: { digest(algorithm: 'SHA-256', data: Uint8Array): Promise<ArrayBuffer> };
};

declare class TextEncoder {
  encode(text: string): Uint8Array<ArrayBuffer>;
}

// Named by the core only because it still imports files that are not its own: `URL` by the update feed reader
// (src/update-feed.ts, reached through the app settings), `File` by the editor's interface to the app
// (src/desktop.ts, imported for its types). Both go once those imports are separated.
declare class URL {
  constructor(url: string);
  protocol: string;
}
interface File {}
