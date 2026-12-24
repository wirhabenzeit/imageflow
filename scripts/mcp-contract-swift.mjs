// What scripts/generate-mcp-contract.mjs writes for the native app from the Zod schemas of src/mcp-contract.ts and
// src/mcp-results.ts: the rules its validator follows, and the Swift types of arguments and results. It knows the
// constructs the schemas use and refuses any other, so a new one fails the build instead of being checked wrongly.

const defOf = (schema) => schema._zod.def;
const refuse = (what, schema) => { throw new Error('The Swift contract has no form for ' + what + (schema ? ' (' + defOf(schema).type + ')' : '') + '. Teach scripts/mcp-contract-swift.mjs and the ImageFlowAgents library about it.'); };

// MARK: Rules

// The rules between fields and on texts that are functions in TypeScript, by their message. Each is written by hand in
// AgentRules.swift under the name it has here.
const writtenRules = new Map(Object.entries({
  'This identifier is reserved.': 'notInherited',
  'Use a spread ID or a string such as "$chapter" for a batch reference.': 'batchReference',
  'Declare at least one page; use an empty object for a blank page.': 'somePage',
  'Contact sheets require maxEdge of at least 128 pixels.': 'contactSheetEdge',
  'Choose either a box or an element.': 'boxOrElement',
  'Choose either a cover box or a cover element.': 'boxOrElement',
  'A cover fixture uses cover and cases. Interior layouts, formats and contact sheet previews are separate requests.': 'coverFixture',
  'Choose a spread or the cover.': 'address',
  'Choose a spread (with an optional page) or cover: true.': 'address',
  'The cover has no pages.': 'coverWithoutPages',
  'Give from, to or both.': 'someEnd',
  'A box has one source, and only photos have crops or focus.': 'boxSource',
  'Use document or cover for layout-wide settings, spread with a spread ID, or box/element with an owner and a spread or cover target.': 'parameterTarget',
}));

/** The message of a schema or check that has one of its own; every one here is a fixed text. */
function messageOf({ error }) {
  if (!error) return undefined;
  const message = error({});
  if (message !== undefined && typeof message !== 'string') refuse('a message that depends on the value');
  return message;
}

/** A JavaScript pattern for ICU, whose `$` also stands before a last line end and whose `\d` takes any script's digits. */
function icuPattern({ source, flags }) {
  if (flags) refuse('the flags of /' + source + '/' + flags);
  let out = '', inClass = false;
  for (let at = 0; at < source.length; at++) {
    const letter = source[at];
    if (letter === '\\') {
      const next = source[++at];
      if (next === 'd') out += inClass ? '0-9' : '[0-9]';
      else if (/[.$/\\-]/.test(next)) out += '\\' + next;
      else refuse('\\' + next + ' in /' + source + '/');
    } else if (letter === '[') { inClass = true; out += letter; }
    else if (letter === ']') { inClass = false; out += letter; }
    else if (letter === '$' && !inClass) out += '\\z';
    else if (letter === '.' && !inClass) refuse('. in /' + source + '/');
    else out += letter;
  }
  return out;
}

function checkRule(check, tool) {
  const def = check._zod.def, message = messageOf(def);
  const rule = (() => {
    if (def.abort) refuse('a check that ends the others');
    switch (def.check) {
      case 'min_length': return { check: 'minLength', limit: def.minimum };
      case 'max_length': return { check: 'maxLength', limit: def.maximum };
      case 'greater_than': return { check: def.inclusive ? 'atLeast' : 'above', limit: def.value };
      case 'less_than': return { check: def.inclusive ? 'atMost' : 'below', limit: def.value };
      case 'number_format': if (def.format === 'safeint') return { check: 'integer' }; break;
      case 'overwrite': if (def.tx('  a b ') === 'a b') return { check: 'trim' }; break;
      case 'string_format':
        if (def.format === 'starts_with') return { check: 'startsWith', prefix: def.prefix };
        if (def.format === 'regex') return { check: 'pattern', pattern: icuPattern(def.pattern), message: 'Invalid string: must match pattern ' + def.pattern };
        if (def.format === 'uuid') return { check: 'pattern', pattern: icuPattern(def.pattern), message: 'Invalid UUID' };
        break;
      case 'custom': {
        // A superRefine carries no function that could be read here. Only a tool's own arguments have one.
        if (!def.fn) return tool ? { check: 'rule', rule: tool } : refuse('a superRefine inside the arguments');
        const units = /^\((\w+)\) => \1\.length <= (\d+)$/.exec(def.fn.toString());
        if (units) return { check: 'maxUnits', limit: Number(units[2]) };
        const folders = /^Use a path relative to the book folder, inside (.+)\.$/.exec(message ?? '');
        if (folders) return { check: 'relativePath', folders: folders[1].split(' or ') };
        if (writtenRules.has(message)) return { check: 'rule', rule: writtenRules.get(message) };
        refuse('the rule “' + (message ?? def.fn) + '”');
      }
    }
    return refuse('the check ' + def.check + ' ' + (def.format ?? ''));
  })();
  return message === undefined ? rule : { ...rule, message };
}

/** The rules of every tool's arguments: a list of schemas that name each other by their place in it. */
export function rulesFor(schemas, formerNames) {
  const nodes = [], places = new Map();
  const place = (schema, tool) => {
    const def = defOf(schema), child = (inner) => place(inner);
    const node = (() => {
      switch (def.type) {
        case 'string': case 'number': case 'boolean': return { type: def.type };
        case 'enum': return { type: 'oneOf', values: Object.values(def.entries) };
        case 'literal': return { type: 'oneOf', values: def.values };
        case 'array': return { type: 'array', item: child(def.element) };
        case 'record': return { type: 'record', key: child(def.keyType), item: child(def.valueType) };
        case 'optional': return { type: 'optional', item: child(def.innerType) };
        case 'nullable': return { type: 'nullable', item: child(def.innerType) };
        case 'default': return { type: 'default', item: child(def.innerType), value: def.defaultValue };
        case 'union': return def.discriminator
          ? { type: 'choice', key: def.discriminator, options: def.options.map((option) => [defOf(defOf(option).shape[def.discriminator]).values[0], child(option)]) }
          : { type: 'union', options: def.options.map(child) };
        case 'object': {
          if (defOf(def.catchall ?? schema).type !== 'never') refuse('arguments that take unknown keys', schema);
          return { type: 'object', fields: Object.entries(def.shape).map(([name, field]) => {
            const { optin, optout } = field._zod;
            // What an absent field comes to: an issue, nothing, or a default.
            if (optin === 'optional' && optout !== 'optional') refuse('the optional field ' + name, field);
            return [name, optin === undefined ? 'required' : optin === 'optional' ? 'optional' : 'defaulted', child(field)];
          }) };
        }
      }
      return refuse('a value', schema);
    })();
    // A number format is a schema that is its own first check.
    const checks = [...(schema._zod.traits.has('$ZodCheck') ? [schema] : []), ...(def.checks ?? [])].map((check) => checkRule(check, tool));
    const message = messageOf(def);
    const text = JSON.stringify({ ...node, ...(message === undefined ? {} : { message }), ...(checks.length ? { checks } : {}) });
    if (!places.has(text)) { places.set(text, nodes.length); nodes.push(text); }
    return places.get(text);
  };
  const tools = Object.fromEntries(Object.entries(schemas).map(([tool, schema]) => [tool, place(schema, tool)]));
  // One schema a line, so a change shows as one.
  return '{\n"tools": ' + JSON.stringify(tools) + ',\n"formerNames": ' + JSON.stringify(formerNames) + ',\n"schemas": [\n' + nodes.join(',\n') + '\n]\n}\n';
}

// MARK: Swift types

const reserved = new Set(['as', 'break', 'case', 'catch', 'class', 'continue', 'default', 'defer', 'do', 'else', 'enum', 'extension', 'false',
  'for', 'func', 'guard', 'if', 'import', 'in', 'init', 'inout', 'internal', 'is', 'let', 'nil', 'operator', 'private', 'protocol', 'public',
  'repeat', 'return', 'self', 'static', 'struct', 'subscript', 'super', 'switch', 'throw', 'throws', 'true', 'try', 'typealias', 'var', 'where', 'while']);
const quoted = (name) => reserved.has(name) ? '`' + name + '`' : name;
const camel = (name) => name.replace(/[^a-zA-Z0-9]+(.)/g, (_, letter) => letter.toUpperCase());
const capitalized = (name) => name[0].toUpperCase() + name.slice(1);
const literal = (value) => JSON.stringify(value);

// The names of the shapes a union chooses from, by the field it is the value of.
const optionNames = {
  target: ['spread', 'page', 'cover', 'box', 'element', 'picker', 'contactSheet'],
  image: ['page', 'cover', 'contactSheet', 'picker'],
};
// Names of types that several places share, where the field's own name says too little; with the values where fields of one name differ.
const sharedNames = { 'page left|right': 'PageSide', 'bounds trim|bleed': 'PreviewBounds', 'format png|jpeg': 'ImageFormat', 'source built-in|imported': 'TemplateSource',
  'state ready|error': 'State', 'bundle passed|failed|not-run': 'CheckOutcome', 'layout completed|failed|not-run': 'RenderOutcome',
  case: 'FixtureCase', kind: 'SourceKind', defaultSide: 'SyncSide', side: 'PrintSide', page: 'PageNumbers', template: 'TemplateVersion' };

/** A schema without what may be left out or null around it. */
function unwrapped(schema) {
  let optional = false, nullable = false, defaulted = false;
  for (;;) {
    const def = defOf(schema);
    if (def.type === 'optional') optional = true;
    else if (def.type === 'nullable') nullable = true;
    else if (def.type === 'default') defaulted = true;
    else return { schema, optional: optional && !defaulted, nullable };
    schema = def.innerType;
  }
}
const isConstant = (schema) => defOf(schema).type === 'literal' && defOf(schema).values.length === 1;
const isScalar = (schema) => ['string', 'number', 'boolean'].includes(defOf(schema).type);

/** The Swift types of every tool's arguments and results. `raw` are the schemas whose values stay JSON. */
export function swiftFor({ inputs, outputs, raw }) {
  // Whether a schema gets a type of its own, and what tells it from another.
  const kind = (schema) => {
    const def = defOf(schema);
    if (raw.has(schema)) return undefined;
    if (def.type === 'enum') return 'enum';
    if (def.type === 'object' && Object.keys(def.shape).length) return 'struct';
    if (def.type === 'union' && !def.options.every(isScalar)) return 'union';
    return undefined;
  };
  const signature = (schema) => {
    const { schema: inner, optional, nullable } = unwrapped(schema), def = defOf(inner);
    const own = raw.has(inner) ? 'raw' : def.type === 'enum' ? Object.values(def.entries).join('|') : def.type === 'literal' ? literal(def.values)
      : def.type === 'object' ? '{' + Object.entries(def.shape).map(([name, field]) => name + ':' + signature(field)) + '}' + (def.catchall ? defOf(def.catchall).type : '')
      : def.type === 'union' ? '(' + def.options.map(signature).join('/') + ')' : def.type === 'array' ? '[' + signature(def.element) + ']'
      : def.type === 'record' ? '<' + signature(def.valueType) + '>' : def.type + (inner._zod.traits.has('$ZodCheckNumberFormat') ? ' integer' : '');
    return own + (optional ? '?' : '') + (nullable ? '|null' : '');
  };
  const singular = (name) => name.replace(/s$/, '');
  const children = (schema, name) => {
    const def = defOf(schema);
    if (def.type === 'object') return Object.entries(def.shape).map(([key, field]) => [unwrapped(field).schema, key]);
    if (def.type === 'array') return [[unwrapped(def.element).schema, singular(name)]];
    if (def.type === 'record') return [[unwrapped(def.valueType).schema, singular(name)]];
    if (def.type === 'union') return def.options.map((option) => [option, name]);
    return [];
  };
  const uses = new Map();
  const visit = (schema, name) => {
    if (raw.has(schema)) return;
    if (kind(schema)) {
      const key = signature(schema), found = uses.get(key);
      if (found) { found.count++; return; }
      uses.set(key, { count: 1, schema, name });
    }
    for (const [child, childName] of children(schema, name)) visit(child, childName);
  };
  for (const schema of [...Object.values(inputs), ...Object.values(outputs)]) for (const [child, name] of children(schema, '')) visit(child, name);
  const shared = new Map(), taken = new Set();
  for (const [key, { count, schema, name }] of uses) {
    if (count < 2) continue;
    const swift = 'Agent' + (sharedNames[name + ' ' + key] ?? sharedNames[name] ?? capitalized(camel(name)));
    if (taken.has(swift)) throw new Error('Two shared types would be ' + swift + ': name “' + name + ' ' + key.slice(0, 200) + '” in sharedNames.');
    taken.add(swift);
    shared.set(key, { swift, schema });
  }

  /** The Swift type of a value; types of its own that are used once are added to `nested`. */
  const typeOf = (schema, name, nested) => {
    const def = defOf(schema);
    if (raw.has(schema)) return 'AgentValue';
    if (kind(schema)) {
      const found = shared.get(signature(schema));
      if (found) return found.swift;
      const swift = capitalized(camel(name));
      nested.push([swift, schema]);
      return swift;
    }
    const inner = (item) => { const { schema: value, nullable } = unwrapped(item); return typeOf(value, singular(name), nested) + (nullable ? '?' : ''); };
    switch (def.type) {
      case 'string': return 'String';
      case 'boolean': return 'Bool';
      case 'number': return schema._zod.traits.has('$ZodCheckNumberFormat') ? 'Int' : 'Double';
      case 'array': return '[' + inner(def.element) + ']';
      case 'record': return 'AgentMap<' + inner(def.valueType) + '>';
      case 'object': return 'AgentMap<AgentValue>';
      case 'union': return def.options.every((option) => defOf(option).type === 'string') ? 'String' : 'AgentValue';
    }
    return refuse('the type of ' + name, schema);
  };

  const enumeration = (name, schema, indent) => {
    const cases = Object.values(defOf(schema).entries).map((value) => quoted(camel(value)) + (camel(value) === value ? '' : ' = ' + literal(value)));
    return [indent + 'public enum ' + name + ': String, Codable, CaseIterable, Sendable { case ' + cases.join(', ') + ' }'];
  };
  const union = (name, schema, indent, field) => {
    const nested = [], options = defOf(schema).options, objects = options.filter((option) => defOf(option).type === 'object');
    const names = objects.length ? optionNames[field] : [];
    if (names?.length !== objects.length) throw new Error('Name the shapes of ' + field + ' in optionNames.');
    const found = options.map((option) => {
      const def = defOf(option);
      if (def.type === 'object') { const label = names[objects.indexOf(option)]; return { label, type: typeOf(option, label, nested), test: (type) => type + '.form.fits(value)' }; }
      if (isConstant(option)) return { label: camel(String(def.values[0])), constant: def.values[0] };
      if (def.type === 'boolean') return { label: 'bool', type: 'Bool', test: () => 'case .bool = value' };
      if (def.type === 'array') return { label: 'list', type: typeOf(option, field, nested), test: () => 'case .list = value' };
      return refuse('an option of ' + field, option);
    });
    return [indent + 'public enum ' + name + ': Codable, Equatable, Sendable {',
      ...nested.flatMap(([child, childSchema]) => declaration(child, childSchema, indent + '    ', field)),
      ...found.map(({ label, type }) => indent + '    case ' + quoted(label) + (type ? '(' + type + ')' : '')),
      indent + '    public init(from decoder: Decoder) throws {',
      indent + '        let value = try AgentValue(from: decoder).value',
      ...found.map(({ label, type, test, constant }) => indent + '        if ' + (type ? test(type) + ' { self = .' + label + '(try ' + type + '(from: decoder)); return }'
        : 'value == .text(' + literal(constant) + ') { self = .' + label + '; return }')),
      indent + '        throw AgentShapeError("' + field + '")',
      indent + '    }',
      indent + '    public func encode(to encoder: Encoder) throws {',
      indent + '        switch self {',
      ...found.map(({ label, type, constant }) => indent + '        case .' + label + (type ? '(let value): try value.encode(to: encoder)' : ': try ' + literal(constant) + '.encode(to: encoder)')),
      indent + '        }', indent + '    }', indent + '}'];
  };
  const struct = (name, schema, indent, conformances = 'Codable, Equatable, Sendable') => {
    const nested = [], shape = Object.entries(defOf(schema).shape), catchall = defOf(schema).catchall, loose = !!catchall && defOf(catchall).type === 'unknown';
    const constants = [], fields = [];
    for (const [key, field] of shape) {
      const { schema: inner, optional, nullable } = unwrapped(field);
      if (isConstant(inner) && !optional && !nullable) { constants.push([key, defOf(inner).values[0]]); fields.push({ key, constant: defOf(inner).values[0] }); continue; }
      // Only ever true or absent.
      if (isConstant(inner) && defOf(inner).values[0] === true && optional && !nullable) { fields.push({ key, flag: true, type: 'Bool' }); continue; }
      const type = typeOf(inner, key, nested);
      fields.push({ key, optional, type: nullable && optional ? 'AgentNullable<' + type + '>?' : nullable || optional ? type + '?' : type });
    }
    const stored = fields.filter(({ type }) => type), inside = indent + '    ';
    const lines = [indent + 'public struct ' + name + ': ' + conformances + ' {'];
    for (const [child, childSchema] of nested) lines.push(...declaration(child, childSchema, inside, shape.map(([key]) => key).find((key) => capitalized(camel(key)) === child || capitalized(camel(singular(key))) === child)));
    lines.push(...stored.map(({ key, type }) => inside + 'public var ' + quoted(key) + ': ' + type));
    if (loose) lines.push(inside + '/// What a later version adds, or docs/mcp.md alone describes.', inside + 'public var more: AgentMap<AgentValue>');
    const parameters = [...stored.filter(({ optional, flag }) => !optional && !flag).map(({ key, type }) => key + ': ' + type),
      ...stored.filter(({ optional }) => optional).map(({ key, type }) => key + ': ' + type + ' = nil'), ...stored.filter(({ flag }) => flag).map(({ key }) => key + ': Bool = false'),
      ...(loose ? ['more: AgentMap<AgentValue> = [:]'] : [])];
    const assigned = [...stored.map(({ key }) => 'self.' + key + ' = ' + quoted(key)), ...(loose ? ['self.more = more'] : [])];
    lines.push(inside + 'public init(' + parameters.join(', ') + ') {', ...assigned.map((line) => inside + '    ' + line), inside + '}');
    const required = shape.filter(([, field]) => !unwrapped(field).optional).map(([key]) => key);
    const list = (keys) => '[' + keys.map(literal).join(', ') + ']';
    lines.push(inside + 'static let form = AgentForm(required: ' + list(required) + ', known: ' + list(shape.map(([key]) => key)) + ', isOpen: ' + !!(loose || !catchall)
      + (constants.length ? ', constants: [' + constants.map(([key, value]) => literal(key) + ': ' + (typeof value === 'boolean' ? '.bool(' + value + ')' : '.text(' + literal(value) + ')')).join(', ') + ']' : '') + ')');
    lines.push(inside + 'public init(from decoder: Decoder) throws {', inside + '    ' + (stored.length || loose ? 'let fields = ' : '_ = ') + 'try AgentReader(decoder, Self.form)',
      ...stored.map(({ key, optional, flag }) => inside + '    self.' + key + ' = try fields.' + (flag ? 'flag' : optional ? 'optional' : 'required') + '(' + literal(key) + ')'),
      ...(loose ? [inside + '    more = try fields.rest()'] : []), inside + '}');
    lines.push(inside + 'public func encode(to encoder: Encoder) throws {', inside + '    ' + (fields.length || loose ? 'var' : 'let') + ' fields = AgentWriter(encoder)',
      ...fields.map(({ key, optional, flag, constant }) => inside + '    try fields.' + (constant !== undefined ? 'required(' + literal(key) + ', ' + literal(constant)
        : (flag ? 'flag' : optional ? 'optional' : 'required') + '(' + literal(key) + ', ' + quoted(key)) + ')'),
      ...(loose ? [inside + '    try fields.rest(more)'] : []), ...(fields.length || loose ? [] : [inside + '    _ = fields']), inside + '}', indent + '}');
    return lines;
  };
  const declaration = (name, schema, indent = '', field = '') => {
    switch (kind(schema)) {
      case 'enum': return enumeration(name, schema, indent);
      case 'union': return union(name, schema, indent, field);
      default: return struct(name, schema, indent);
    }
  };

  const tools = Object.keys(inputs).map((name) => ({ name, label: camel(name), type: capitalized(camel(name)) }));
  const blocks = ['// Generated by scripts/generate-mcp-contract.mjs from src/mcp-contract.ts and src/mcp-results.ts. Do not edit: change the\n'
    + '// schemas and run `npm run generate:mcp-contract`.',
  '/// The tools agents call, by the names they are listed with.\npublic enum AgentTool: String, CaseIterable, Sendable {\n' + tools.map(({ name, label }) => '    case ' + label + ' = ' + literal(name)).join('\n') + '\n}',
  '/// A call whose arguments were checked.\npublic enum AgentCall: Equatable, Sendable {\n' + tools.map(({ label, type }) => '    case ' + label + '(' + type + 'Arguments)').join('\n') + '\n\n'
    + '    init(_ tool: AgentTool, _ arguments: AgentValue) throws {\n        switch tool {\n'
    + tools.map(({ label, type }) => '        case .' + label + ': self = .' + label + '(try arguments.decoded(as: ' + type + 'Arguments.self))').join('\n') + '\n        }\n    }\n'
    + '    public var tool: AgentTool {\n        switch self {\n' + tools.map(({ label }) => '        case .' + label + ': return .' + label).join('\n') + '\n        }\n    }\n}'];
  for (const { swift, schema } of shared.values()) blocks.push(declaration(swift, schema, '', uses.get(signature(schema)).name).join('\n'));
  for (const { name, type } of tools) {
    blocks.push(struct(type + 'Arguments', inputs[name], '').join('\n'));
    blocks.push(struct(type + 'Result', outputs[name], '', 'AgentResult').join('\n'));
  }
  return blocks.join('\n\n') + '\n';
}
