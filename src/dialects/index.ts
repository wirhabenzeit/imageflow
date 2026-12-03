import type { TextDialect } from '../text-dialect';
import { textDialectId } from '../source-locations';
import { obsidian } from './obsidian';

/** Every dialect this build prints, in the order the Inspector offers them. A new one is a file here and an entry below. */
export const dialects: readonly TextDialect[] = [obsidian];

/** The dialect with an ID, or undefined for plain Markdown and for one this build does not know, which prints as plain Markdown. */
export const dialectOf = (id: string | undefined) => id === undefined ? undefined : dialects.find((dialect) => dialect.id === id);

/** The dialect a text of the book is written in, by the text's ID. */
export const textDialect = (texts: Readonly<Record<string, unknown>>, id: string) => dialectOf(textDialectId(texts[id]));
