import { resolve } from 'node:path';
import { copySample } from '../desktop/sample-book.mjs';

/**
 * Makes a book from the starter sample as scripts/lean-starter.mjs prepares it for a run of the unit tests: the same
 * template, texts and photos, without the weight of the 24-megapixel photographs and the vendored map library. For tests
 * that need a real book, not the shipped files; those use `copySample` of desktop/sample-book.mjs.
 */
export const copyLeanStarter = (destination: string) => copySample(resolve('.build/unit/sample/starter'), destination);
