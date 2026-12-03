import type { Blockquote, RootContent } from 'mdast';

/**
 * The syntax an app adds to Markdown (ADR 0015, Dialects), as a book prints it. A dialect is the only place that knows
 * the syntax: the renderer (src/markdown.ts) asks it at four points and knows no app. It is pure and reads the text
 * alone, so a text prints the same on every Mac. Which dialect a text is written in is stored with the text's
 * reference in project.json (`dialect`), never found out from where its file is.
 *
 * What a dialect produces stays inside the template contract: the block types of `MarkdownBlock`, and the elements and
 * attributes docs/template-api/css-contract.md lists.
 */
export interface TextDialect {
  /** As a text's reference names it. */
  id: string;
  /** As the Inspector's Syntax control names it. */
  label: string;
  /**
   * The text as it is parsed. Whatever it blanks or replaces keeps its length, one UTF-16 unit for each, so offsets
   * still count from the start of the file: the text flow and the editors tell blocks apart by them.
   */
  prepare?(body: string): string;
  /** The value of a parsed text node or URL as it prints: what `prepare` replaced, put back. */
  text?(value: string): string;
  /** The children of one node with the dialect's inline syntax resolved. */
  inline?(children: readonly RootContent[]): DialectInline[];
  /** A blockquote the dialect gives a meaning of its own, such as a callout; undefined for any other. */
  quote?(node: Blockquote): DialectQuote | undefined;
  /** A source text as it prints, for excerpts and word counts, which do not parse it. */
  printed?(text: string): string;
}

/** An element a dialect may open and close around inline content. */
export type DialectTag = 'mark';
export type DialectInline = { node: RootContent } | { text: string } | { open: DialectTag } | { close: DialectTag };
/** The blockquote's attributes and what it holds; a child may carry attributes of its own. It is kept even when empty. */
export type DialectQuote = { attributes: Record<string, string>; children: { node: RootContent; attributes?: Record<string, string> }[] };
