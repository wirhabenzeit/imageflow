// Writes the Swift types of the messages between the app and its pages from the schema's JSON Schema (src/page-protocol.ts
// pageProtocolDocument). It knows the few constructs the schema uses and refuses any other, so a new one fails the build
// instead of turning into a wrong type.

export const pageSwiftPath = 'mac/Sources/Protocol/PageProtocol.generated.swift';

// JSON whose content the messages leave open keeps the order of its keys, as a value of BookCore.
const ofBookCore = { Value: 'Value', EditOperation: 'EditOperation', EditDropAddress: 'Record', EditBar: 'Record' };
const reserved = new Set(['as', 'break', 'case', 'catch', 'class', 'continue', 'default', 'defer', 'do', 'else', 'enum',
  'extension', 'false', 'for', 'func', 'guard', 'if', 'import', 'in', 'init', 'inout', 'internal', 'is', 'let', 'nil',
  'operator', 'private', 'protocol', 'public', 'repeat', 'rethrows', 'return', 'self', 'static', 'struct', 'subscript',
  'super', 'switch', 'throw', 'throws', 'true', 'try', 'typealias', 'var', 'where', 'while']);
const identifier = (name) => reserved.has(name) ? '`' + name + '`' : name;
const capitalized = (name) => name[0].toUpperCase() + name.slice(1);

/** A schema's Swift type, whether it may be null, and the nested structs it needs. */
function swiftType(schema, property, nested) {
  const isNull = (item) => item.type === 'null';
  if (schema.anyOf && schema.anyOf.length === 2 && schema.anyOf.some(isNull)) {
    const inner = swiftType(schema.anyOf.find((item) => !isNull(item)), property, nested);
    return { type: inner.type, nullable: true };
  }
  if (Array.isArray(schema.type) && schema.type.length === 2 && schema.type.includes('null')) {
    const inner = swiftType({ ...schema, type: schema.type.find((type) => type !== 'null') }, property, nested);
    return { type: inner.type, nullable: true };
  }
  if (schema.$ref) return { type: ofBookCore[schema.$ref] ?? schema.$ref };
  if (schema.type === 'string') return { type: 'String' };
  if (schema.type === 'integer') return { type: 'Int' };
  if (schema.type === 'number') return { type: 'Double' };
  if (schema.type === 'boolean') return { type: 'Bool' };
  if (schema.type === 'array') {
    const item = swiftType(schema.items, property.replace(/s$/, ''), nested);
    return { type: '[' + item.type + (item.nullable ? '?' : '') + ']' };
  }
  if (schema.type === 'object' && schema.properties) {
    const name = capitalized(property);
    nested.push([name, schema]);
    return { type: name };
  }
  if (schema.type === 'object' && typeof schema.additionalProperties === 'object') {
    const item = swiftType(schema.additionalProperties, property.replace(/s$/, ''), nested);
    return { type: '[String: ' + item.type + ']' };
  }
  // A value the schema leaves open: the envelope's payload, which each use names.
  if (!Object.keys(schema).some((key) => !key.startsWith('$'))) return { type: 'Payload', generic: true };
  throw new Error('No Swift type for ' + property + ': ' + JSON.stringify(schema));
}

function struct(name, schema, conformances, indent = '', members = []) {
  if (schema.type !== 'object') throw new Error(name + ' is not an object.');
  const nested = [];
  const keys = [];
  const taken = [];
  let renamed = false;
  let generic = false;
  const fields = Object.entries(schema.properties ?? {}).map(([key, value]) => {
    const swift = value.swift ?? key;
    renamed ||= swift !== key;
    keys.push(swift === key ? identifier(key) : identifier(swift) + ' = ' + JSON.stringify(key));
    const found = swiftType(value, swift, nested);
    generic ||= !!found.generic;
    const optional = !(schema.required ?? []).includes(key);
    // An optional field has a default, so a value can be built without it; a required one that may be null does not.
    const property = optional ? 'var ' + identifier(swift) + ': ' + found.type + '? = nil'
      : 'let ' + identifier(swift) + ': ' + found.type + (found.nullable ? '?' : '');
    taken.push([identifier(swift), found.type + (optional || found.nullable ? '?' : ''), optional]);
    return indent + '    public ' + property;
  });
  const lines = [indent + 'public struct ' + name + (generic ? '<Payload: Codable & Equatable & Sendable>' : '') + ': ' + conformances + ' {'];
  lines.push(...members.map((member) => indent + '    ' + member));
  for (const [child, childSchema] of nested) lines.push(struct(child, childSchema, 'Codable, Equatable, Sendable', indent + '    '));
  lines.push(...fields);
  // The memberwise initialiser the compiler writes stays internal, and the app builds these types in another module.
  lines.push(indent + '    public init(' + taken.map(([property, type, optional]) => property + ': ' + type + (optional ? ' = nil' : '')).join(', ') + ') {');
  lines.push(...taken.map(([property]) => indent + '        self.' + property + ' = ' + property));
  lines.push(indent + '    }');
  if (renamed) lines.push(indent + '    enum CodingKeys: String, CodingKey { case ' + keys.join(', ') + ' }');
  lines.push(indent + '}');
  return lines.join('\n');
}

/** One of several objects, told apart by the constant in one of their members: an enum with a case for each, which has the others' values. */
function union(name, schema, conformances) {
  const options = schema.oneOf ?? schema.anyOf, constants = (option) => Object.keys(option.properties ?? {}).filter((key) => typeof option.properties[key].const === 'string');
  const tag = constants(options[0]).find((key) => options.every((option) => constants(option).includes(key) && option.required?.includes(key)));
  if (!tag) throw new Error('No member tells the ' + name + 's apart.');
  const cases = options.map((option) => {
    const nested = [], fields = Object.entries(option.properties).filter(([key]) => key !== tag).map(([key, value]) => {
      const { type, nullable, generic } = swiftType(value, key, nested);
      if (nested.length || generic || nullable) throw new Error('No Swift type for ' + name + '.' + key + '.');
      return { key, type, optional: !(option.required ?? []).includes(key) };
    });
    return { value: option.properties[tag].const, fields };
  });
  const keys = [...new Set([tag, ...cases.flatMap(({ fields }) => fields.map(({ key }) => key))])];
  const given = ({ fields }) => fields.length ? '(' + fields.map(({ key }) => 'let ' + identifier(key)).join(', ') + ')' : '';
  return [
    'public enum ' + name + ': ' + conformances + ' {',
    ...cases.map(({ value, fields }) => '    case ' + identifier(value) + (fields.length ? '(' + fields.map(({ key, type, optional }) => key + ': ' + type + (optional ? '? = nil' : '')).join(', ') + ')' : '')),
    '    /// What the message calls it.',
    '    public var ' + identifier(tag) + ': String {',
    '        switch self {',
    ...cases.map(({ value }) => '        case .' + value + ': ' + JSON.stringify(value)),
    '        }',
    '    }',
    '    enum CodingKeys: String, CodingKey { case ' + keys.map(identifier).join(', ') + ' }',
    '    public init(from decoder: Decoder) throws {',
    '        let values = try decoder.container(keyedBy: CodingKeys.self), ' + tag + ' = try values.decode(String.self, forKey: .' + tag + ')',
    '        switch ' + tag + ' {',
    ...cases.map(({ value, fields }) => '        case ' + JSON.stringify(value) + ': self = .' + value + (fields.length ? '(' + fields.map(({ key, type, optional }) =>
      key + ': try values.decode' + (optional ? 'IfPresent' : '') + '(' + type + '.self, forKey: .' + key + ')').join(', ') + ')' : '')),
    '        default: throw DecodingError.dataCorruptedError(forKey: .' + tag + ', in: values, debugDescription: "There is no ' + name + ' \\(' + tag + ').")',
    '        }',
    '    }',
    '    public func encode(to encoder: Encoder) throws {',
    '        var values = encoder.container(keyedBy: CodingKeys.self)',
    '        try values.encode(' + identifier(tag) + ', forKey: .' + tag + ')',
    '        switch self {',
    ...cases.flatMap((one) => one.fields.length ? ['        case .' + one.value + given(one) + ':',
      ...one.fields.map(({ key, optional }) => '            try values.encode' + (optional ? 'IfPresent' : '') + '(' + identifier(key) + ', forKey: .' + key + ')')]
      : ['        case .' + one.value + ': break']),
    '        }',
    '    }',
    '}',
  ].join('\n');
}

/** The Swift types of the messages between the app and the editor page. */
export function pageSwiftFor({ version, maxMessage, maxRequests, timeoutMs, types, errors, appAsks, pageAsks, renderAsks, pageEvents, appEvents }) {
  const asks = new Map([['AppAsk', appAsks], ['PageAsk', pageAsks], ['RenderAsk', renderAsks]].flatMap(([type, requests]) => requests.map((request) => [request.name, { ...request, type }])));
  const camel = (name) => name.replace(/-(.)/g, (_, letter) => letter.toUpperCase());
  const blocks = [
    '// Generated by scripts/generate-page-protocol.mjs from src/page-protocol.ts. Do not edit: change the schema and run\n'
      + '// `npm run generate:protocol`.\n'
      + 'import ImageFlowBookCore',
    'public enum PageProtocol {\n    public static let version = ' + version + '\n'
      + '    /// The most UTF-16 code units one message may have.\n    public static let maxMessage = ' + maxMessage + '\n'
      + '    /// The most requests one side may have in flight.\n    public static let maxRequests = ' + maxRequests + '\n'
      + '    /// How long a request waits for its answer unless its sender says otherwise.\n    public static let timeoutMs = ' + timeoutMs + '\n}',
    'public enum PageErrorCode: String, Codable, Equatable, Sendable {\n'
      + errors.map((code) => '    case ' + camel(code) + (camel(code) === code ? '' : ' = ' + JSON.stringify(code))).join('\n') + '\n}',
  ];
  for (const [name, schema] of Object.entries(types)) {
    // zod puts what such a value repeats inside itself under `__shared`.
    if (name in ofBookCore || name === '__shared' || asks.has(name)) continue;
    blocks.push((schema.oneOf || schema.anyOf ? union : struct)(name, schema, 'Codable, Equatable, Sendable'));
  }
  for (const { kind, name, result, type } of asks.values()) {
    blocks.push(struct(name, types[name], type, '',
      ['public typealias Reply = ' + result, 'public static let operation = ' + JSON.stringify(kind)]));
  }
  // An event kind carries one of the types above, which more than one kind may.
  const events = (side, table) => table.map(({ kind, state }) =>
    'public enum ' + side + 'Event' + capitalized(kind) + ': ' + side + 'Event {\n    public typealias State = ' + state
      + '\n    public static let operation = ' + JSON.stringify(kind) + '\n}');
  blocks.push(...events('Page', pageEvents), ...events('App', appEvents));
  return blocks.join('\n\n') + '\n';
}
