import type { z } from 'zod';

// Results every shape of the output schemas occurs in, made from the schemas: with only what is required, and with
// everything, the choices (values of an enum, shapes of a union, null) taken in turn.

type Definition = { type: string; shape?: Record<string, z.core.$ZodType>; element?: z.core.$ZodType; innerType?: z.core.$ZodType; valueType?: z.core.$ZodType;
  options?: z.core.$ZodType[]; values?: unknown[]; entries?: Record<string, string>; checks?: { _zod: { def: { format?: string } } }[]; catchall?: z.core.$ZodType };

function sample(schema: z.core.$ZodType, turn: number | undefined): unknown {
  const def = schema._zod.def as unknown as Definition, pick = <T>(items: T[]) => items[(turn ?? 0) % items.length];
  switch (def.type) {
    case 'optional': return turn === undefined ? undefined : sample(def.innerType!, turn);
    case 'nullable': return (turn ?? 0) % 3 === 1 ? null : sample(def.innerType!, turn);
    case 'string': return def.checks?.some((check) => check._zod.def.format === 'regex') ? 'a1'.repeat(32) : pick(['Text', 'é “quoted” "\n', '😀']);
    case 'number': return pick([1, 2.5, 0, -0.001, 1e21]);
    case 'boolean': return pick([true, false]);
    case 'literal': return pick(def.values!);
    case 'enum': return pick(Object.values(def.entries!));
    case 'union': return sample(pick(def.options!), turn);
    case 'array': return turn === undefined ? [] : [sample(def.element!, turn), sample(def.element!, turn + 1)];
    case 'record': return turn === undefined ? {} : { zeta: sample(def.valueType!, turn), alpha: sample(def.valueType!, turn + 1), 7: sample(def.valueType!, turn) };
    case 'object': {
      const fields = Object.entries(def.shape!).map(([key, field]) => [key, sample(field, turn)]).filter(([, value]) => value !== undefined);
      const isLoose = (def.catchall?._zod.def as Definition | undefined)?.type === 'unknown';
      return Object.fromEntries(turn !== undefined && isLoose ? [...fields, ['later', { list: [1, null, 'x'], b: true, a: false }]] : fields);
    }
  }
  throw new Error('No sample of ' + def.type + '.');
}

export function results(schema: z.ZodType): unknown[] {
  const made = [undefined, ...Array.from({ length: 12 }, (_, turn) => turn)].map((turn) => schema.parse(sample(schema, turn)));
  return [...new Set(made.map((result) => JSON.stringify(result)))].map((text) => JSON.parse(text) as unknown);
}
