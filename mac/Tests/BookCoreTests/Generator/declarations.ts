// What the app takes of the declarations that a template's page reports, written as a schema. TemplateSchema.swift says the same in Swift; these are the answers it
// is compared with.
import { z } from 'zod';
import { coverFormatSchema } from '../../../../src/cover';
import { barSchema, controlsSchema } from '../../../../src/controls';
import type { TemplateInfo } from '../../../../src/desktop';
import { formatSchema } from '../../../../src/format';
import { parameterSchema } from '../../../../src/parameters';
import { identifier } from '../../../../src/project';

const maxReply = 8 * 1024 * 1024;
const name = z.string();
const parameters = z.record(identifier, parameterSchema);
const controls = { controls: controlsSchema, bar: barSchema };
const element = z.looseObject({ label: name, parameters, ...controls,
  editor: z.looseObject({ label: name.optional(), parameters: z.array(identifier), spread: z.array(identifier).optional(),
    presentation: z.enum(['dialog', 'inline']) }).optional() });
const box = z.looseObject({ type: z.enum(['photo', 'markdown', 'photoSet']), label: name, parameters, ...controls,
  flowOrder: z.number().optional(), composition: identifier.optional(), min: z.number().optional(), max: z.number().optional() });
const layout = { label: name, parameters, controls: controlsSchema, boxes: z.record(identifier, box), elements: z.record(identifier, element) };
const options = z.record(z.string(), name);

// The shape of TemplateInfo (src/desktop.ts) as the app reads it. Unknown
// fields pass, as a later template API adds some.
const infoSchema = z.looseObject({
  id: identifier, version: name, label: name.optional(), description: name.optional(), preview: name.optional(),
  basedOn: z.looseObject({ id: identifier, version: name }).optional(),
  parameters, controls: controlsSchema,
  spreads: z.record(identifier, z.looseObject({ ...layout, span: z.enum(['spread', 'page']), sides: z.array(z.enum(['left', 'right'])).optional(),
    declaresAnchors: z.boolean().optional(), declaresCredits: z.boolean().optional(), family: identifier.optional(),
    variant: z.record(identifier, z.union([z.string(), z.number(), z.boolean()])).optional() })),
  coverLayouts: z.record(identifier, z.looseObject({ ...layout, formats: z.array(identifier).optional() })).optional(),
  coverFormats: z.record(identifier, coverFormatSchema).optional(),
  editors: z.record(identifier, z.looseObject({ label: name.optional(), parameters: z.array(identifier),
    presentation: z.enum(['dialog', 'inline']).optional() })).optional(),
  layoutFamilies: z.record(identifier, z.looseObject({ label: name, picker: z.looseObject({ label: name.optional(), component: z.literal(true).optional(),
    choice: z.looseObject({ tag: identifier, options }).optional(),
    choices: z.array(z.looseObject({ tag: identifier, label: name, options })).optional() }).optional() })).optional(),
  openingSpreads: z.array(z.looseObject({})).optional(),
  // These become part of a Content-Security-Policy header: the declaration's own rule for them (templateSchema).
  network: z.array(z.string().regex(/^https:\/\/(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+(:\d{1,5})?$/)).max(20).optional(),
  format: formatSchema, formatId: identifier, formats: z.record(identifier, name),
  structures: z.record(identifier, z.looseObject({})).optional(),
  printFormats: z.record(identifier, formatSchema).optional(),
});

const replySchema = z.union([
  z.strictObject({ error: z.string(), issue: z.looseObject({ path: z.string(), message: z.string() }).optional() }),
  z.strictObject({ info: z.unknown() }),
]);
function parse(json: string): unknown {
  if (json.length > maxReply) throw new Error('The template reported too much.');
  return JSON.parse(json, (key, value) => {
    if (key === '__proto__') throw new Error('The template reported an invalid name.');
    return value;
  });
}

/** The declarations a frame reported, or the error it reported instead. The value itself is returned, not zod's copy,
 *  so nothing of it is reordered or dropped. */
export function readDeclarations(json: string): TemplateInfo {
  const reply = replySchema.parse(parse(json));
  if ('error' in reply) {
    // A template this app cannot run says what is wrong without saying where; the app names the place too.
    const { error, issue } = reply;
    throw new Error(issue?.path && issue.message === error ? 'Template → ' + issue.path.split('.').join(' → ') + ': ' + error : error);
  }
  const checked = infoSchema.safeParse(reply.info);
  if (!checked.success) {
    const [issue] = checked.error.issues;
    throw new Error('Template' + (issue.path.length ? ' → ' + issue.path.map(String).join(' → ') : '') + ': ' + issue.message);
  }
  return reply.info as TemplateInfo;
}
