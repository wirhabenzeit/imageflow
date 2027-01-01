// What the schemas of the app's messages are made with: page-protocol.ts (the pages it talks to) and render-protocol.ts (the pages that draw a book). Each type with a name becomes one of
// that name in Swift (`npm run generate:protocol`).
import { z } from 'zod';

export const types = z.registry<{ id: string }>();
export function named<T extends z.ZodType>(id: string, schema: T): T {
  types.add(schema, { id });
  return schema;
}

export const string = z.string();
export const boolean = z.boolean();
export const number = z.number();
export const int = z.int();
export const page = z.enum(['left', 'right']);

/** Any JSON, `Value` of BookCore in Swift. What it means is a matter of what declares it. */
export const jsonValue = named('Value', z.unknown());
export const done = named('PageActionResult', z.object({ ok: boolean }));

/** Where a drop on a sheet can land, in parts of the sheet's size: its boxes and the drop targets of its photo sets, in the order they are drawn. */
export const sheetPlaces = named('SheetPlaces', z.object({ spread: string, places: z.array(named('SheetPlace', z.object({
  kind: z.enum(['photo', 'markdown', 'set']), id: string, page: page.optional(), x: number, y: number, width: number, height: number,
}))) }));

export type Asks = Record<string, { params: z.ZodType; result: z.ZodType }>;
export const asks = <P extends z.ZodRawShape, R extends z.ZodType>(params: P, result: R) => ({ params: z.object(params), result });
export type AskTypes<T extends Asks> = { [K in keyof T]: { params: z.infer<T[K]['params']>; result: z.infer<T[K]['result']> } };
