import { fixtureCases, fixtureLimits } from './fixtures';
import { capabilities as templateCapabilities, contract1Capabilities, runtimeExports } from './runtime-exports';

// What get_authoring_context says of ImageFlow itself, whatever the book. The native app has a copy
// (scripts/generate-mcp-contract.mjs).
export const contextGuide = 'Start with docs: ["authoring-workflow"]. Use docs for topics, includeExamples for examples and includeSource for files; ' +
  'such calls return just those, without declarations, unless includeTemplate is true. ' +
  'Edit template/ in the workspace. Save book edits with apply_book_changes and verify with check_book.';

export const contextCapabilities = { commands: true, dryRun: true, batchReferences: '$alias', sharedUndo: true, preview: ['page', 'spread', 'picker'],
  maxPreviewEdge: 1600, typescript: true, printPreflight: false, draftPreview: true, contactSheets: true,
  fixtures: { cases: [...fixtureCases], maxLayouts: fixtureLimits.layouts, maxFormats: fixtureLimits.formats,
    maxFixturesPerFormat: fixtureLimits.cellsPerFormat, maxPreviewFixtures: fixtureLimits.previewCells },
  pageAddressing: true, pagePairInsertion: true, elementInspection: true, detailPreviews: true, maxContactSheetSpreads: 12,
  // The supported features are the baseline and its `extensions`: one list in full repeated the other (#136 budget).
  templateApi: { contract: 1, baseline: [...contract1Capabilities],
    extensions: [...templateCapabilities].filter((name) => !(contract1Capabilities as readonly string[]).includes(name)), exports: [...runtimeExports] },
  diagnostics: 'Codes, locations, measurements and suggested fixes.',
  // Short: the starter book's context has a size budget (smoke-mcp-context).
  draftProtection: 'An open editor blocks saves that touch its spread or page, book-wide changes and imports (EDIT_IN_PROGRESS). Dry runs and checks read saved inputs.',
  imports: 'Copy files to inbox/, then call import_sources. One Undo step.',
  idempotency: 'Replay up to 1000 successful requests per open handle. After reopening, the same request returns its retained checkpoint. Find keys with list_book_checkpoints.' };
