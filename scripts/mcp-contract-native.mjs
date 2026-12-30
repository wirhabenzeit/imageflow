import { z } from 'zod';

// What the agent interface of the native app has beyond src/mcp-contract.ts, which is that of the Electron app too: that one refuses books of format 8 and converts none
// (docs/decisions/0019-book-format-8-source-locations.md, section 5). scripts/generate-mcp-contract.mjs reads it. What answers have beyond their schemas is in docs/mcp.md.

const convert = z.enum(['in-place', 'keep-copy']).optional()
  .describe('The user\'s answer to CONVERSION_REQUIRED: save the book in the new format, or keep a copy for ImageFlow 1.1 first. Never decide it yourself.');

/** The schemas of the arguments, by tool. The three tools that edit a book take `convert`. */
export const nativeToolSchemas = (schemas) => ({ ...schemas,
  ...Object.fromEntries(['apply_book_changes', 'import_sources', 'rename_source'].map((name) => [name, schemas[name].safeExtend({ convert })])) });

/** The JSON Schemas that a tool advertises: the shared ones with the added arguments, which use no definition. */
export function nativeInput(name, input) {
  if (!['apply_book_changes', 'import_sources', 'rename_source'].includes(name)) return input;
  const { $schema: _, ...added } = z.toJSONSchema(convert, { io: 'input' });
  return { ...input, properties: { ...input.properties, convert: added } };
}
