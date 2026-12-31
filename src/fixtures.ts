import { z } from 'zod';
import type { Scalar } from './parameters';
import { identifier } from './project';

// Authoring fixtures render layouts with synthetic content in a separate book, so an agent can test layouts that the
// saved book does not use yet, and see how they cope with long, empty or awkward content. Nothing is saved.

export const fixtureCases = ['typical', 'long-text', 'empty', 'portrait-photos', 'malformed-files', 'alternate-files'] as const;
export type FixtureCase = typeof fixtureCases[number];

export const fixtureLimits = {
  layouts: 24, formats: 4, cellsPerFormat: 48, previewCells: 12, diagnostics: 100,
  // Extra renders per check spent finding which fixtures make a fixture book fail.
  isolationRenders: 12,
} as const;

const id = identifier.refine((value) => value.length <= 128, 'Identifiers must be at most 128 characters.');
const fixtureCase = z.enum(fixtureCases);
const values = z.record(id, z.union([z.string().max(1000), z.number(), z.boolean()]));
export const fixtureRequestSchema = z.strictObject({
  layouts: z.array(id).min(1).max(fixtureLimits.layouts).optional()
    .describe('Layout IDs to test, including layouts the book does not use yet. Defaults to every declared layout (at most 24).'),
  formats: z.union([z.literal('all'), z.array(id).min(1).max(fixtureLimits.formats)]).optional()
    .describe('Print format IDs to test (at most four per check), or "all" for the first four declared formats. Defaults to the book\'s current format.'),
  cases: z.array(fixtureCase).min(1).max(fixtureCases.length).optional()
    .describe('Synthetic content cases. Defaults to every case that applies to each layout.'),
  params: values.optional()
    .describe('Values of layout, box and element settings by name, such as { "photoEdge": "bleed" }. Without layouts, tests the layouts that have one.'),
  document: values.optional().describe('Document settings to use instead of the saved ones.'),
  cover: z.strictObject({
    layout: id.describe('Cover layout ID.'),
    pages: z.int().min(0).describe('Interior page count to size the cover against.'),
    format: id.optional().describe('Cover-enabled format ID. Defaults to the active format.'),
  }).optional().describe('Check a cover layout with synthetic content.'),
  preview: z.strictObject({
    printFormat: id.optional().describe('Format whose fixtures appear in the image. Defaults to the first tested format.'),
    cells: z.array(z.strictObject({ layout: id.describe('Layout ID.'), case: fixtureCase.describe('Fixture case.') })).min(1).max(fixtureLimits.previewCells).optional()
      .describe('Fixtures to show, in order. Defaults to the first 12 tested fixtures of that format.'),
    columns: z.int().min(1).max(4).default(3).describe('Fixtures per row.'),
    bounds: z.enum(['trim', 'bleed']).default('trim').describe('Crop to the trimmed page, or include the bleed.'),
    maxEdge: z.int().min(128).max(1600).default(1200).describe('Longest image edge in pixels.'),
    format: z.enum(['png', 'jpeg']).default('png').describe('Image encoding.'),
    guides: z.boolean().default(false).describe('Draw trim and safe-area guides.'),
    labels: z.boolean().default(false).describe('Outline and label every box and element.'),
  }).optional().describe('Return a labelled contact sheet of synthetic fixtures. It never shows the saved book.'),
}).refine(({ cover, layouts, formats, preview }) => !cover || !(layouts || formats || preview),
  'A cover fixture uses cover and cases. Interior layouts, formats and contact sheet previews are separate requests.');

// Settings a fixture check tests at other values than their defaults (API-021): `params` of layouts, their boxes and
// elements, by name, and the book's `document` settings.
export type FixtureValues = { params?: Record<string, Scalar>; document?: Record<string, Scalar> };

export type FixtureSkip = { layout?: string; case?: FixtureCase; format?: string; reason: string };
