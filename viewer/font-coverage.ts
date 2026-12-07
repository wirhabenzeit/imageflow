// `fontCoverage` (desktop/fonts.ts) with DataView instead of Buffer and the browser's DecompressionStream instead of
// zlib: what each bundled font can set, for `fonts` in templates. WOFF2 needs Brotli, which only some browsers decompress.

async function decompress(bytes: Uint8Array, format: string) {
  const stream = new Blob([bytes as BlobPart]).stream().pipeThrough(new DecompressionStream(format as CompressionFormat));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}
const ascii = (bytes: Uint8Array, start: number, end: number) => String.fromCharCode(...bytes.subarray(start, end));
const view = (bytes: Uint8Array) => new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);

async function woff2Cmap(font: Uint8Array) {
  if (ascii(font, 4, 8) === 'ttcf') return;
  const v = view(font);
  let cursor = 48, offset = 0;
  let table: { offset: number; length: number } | undefined;
  const length = () => {
    let value = 0;
    for (let i = 0; i < 5; i++) { const byte = v.getUint8(cursor++); value = value * 128 + (byte & 127); if (!(byte & 128)) return value; }
    throw new Error('Invalid WOFF2 table length.');
  };
  for (let i = 0; i < v.getUint16(12); i++) {
    const flags = v.getUint8(cursor++);
    const tag = flags & 63, version = flags >> 6;
    const custom = tag === 63 ? ascii(font, cursor, cursor += 4) : '';
    const original = length();
    const size = (tag === 10 || tag === 11 ? version !== 3 : version !== 0) ? length() : original;
    if (tag === 0 || custom === 'cmap') table = { offset, length: size };
    offset += size;
  }
  if (!table) return;
  const data = await decompress(font.subarray(cursor, cursor + v.getUint32(20)), 'brotli');
  return data.subarray(table.offset, table.offset + table.length);
}

async function cmapTable(font: Uint8Array) {
  const signature = ascii(font, 0, 4);
  if (signature === 'wOF2') return woff2Cmap(font);
  const woff = signature === 'wOFF';
  const v = view(font);
  for (let i = 0; i < v.getUint16(woff ? 12 : 4); i++) {
    const record = woff ? 44 + i * 20 : 12 + i * 16;
    if (ascii(font, record, record + 4) !== 'cmap') continue;
    const offset = v.getUint32(record + (woff ? 4 : 8)), length = v.getUint32(record + (woff ? 8 : 12));
    const bytes = font.subarray(offset, offset + length);
    return woff && length < v.getUint32(record + 12) ? decompress(bytes, 'deflate') : bytes;
  }
}

export async function fontCoverage(bytes: Uint8Array): Promise<[number, number][] | undefined> {
  const cmap = await cmapTable(bytes);
  if (!cmap) return;
  const v = view(cmap);
  const records = Array.from({ length: v.getUint16(2) }, (_, i) => ({ platform: v.getUint16(4 + i * 8), encoding: v.getUint16(6 + i * 8), offset: v.getUint32(8 + i * 8) }));
  const unicode = ({ platform, encoding }: { platform: number; encoding: number }) => platform === 0 || (platform === 3 && (encoding === 1 || encoding === 10));
  const table = records.filter(unicode).map((record) => ({ ...record, format: v.getUint16(record.offset) }))
    .filter(({ format }) => format === 12 || format === 4).sort((a, b) => (b.format === 12 ? 1 : 0) - (a.format === 12 ? 1 : 0))[0];
  if (!table) return;
  const ranges: [number, number][] = [];
  const add = (first: number, last: number) => {
    const previous = ranges[ranges.length - 1];
    if (previous && first <= previous[1] + 1) previous[1] = Math.max(previous[1], last); else ranges.push([first, last]);
  };
  const at = table.offset;
  if (table.format === 12) {
    for (let i = 0; i < v.getUint32(at + 12); i++) add(v.getUint32(at + 16 + i * 12), v.getUint32(at + 20 + i * 12));
  } else {
    const segments = v.getUint16(at + 6) / 2;
    const ends = at + 14, starts = ends + segments * 2 + 2, deltas = starts + segments * 2, rangeOffsets = deltas + segments * 2;
    for (let i = 0; i < segments; i++) {
      const end = v.getUint16(ends + i * 2), start = v.getUint16(starts + i * 2);
      const delta = v.getInt16(deltas + i * 2), rangeOffset = v.getUint16(rangeOffsets + i * 2);
      for (let code = start; code <= end && code !== 0xffff; code++) {
        const glyph = rangeOffset === 0 ? (code + delta) & 0xffff : v.getUint16(rangeOffsets + i * 2 + rangeOffset + (code - start) * 2);
        if (glyph !== 0) add(code, code);
      }
    }
  }
  ranges.sort((a, b) => a[0] - b[0]);
  return ranges;
}

/** Each bundled font file's coverage, by its file name. Fonts that cannot be read are left out, as in the app. */
export async function bundledFontCoverage(files: Map<string, Uint8Array>) {
  const found: Record<string, [number, number][]> = {};
  for (const [file, bytes] of files) {
    if (!/\.(woff2?|otf|ttf)$/i.test(file)) continue;
    try { const coverage = await fontCoverage(bytes); if (coverage) found[file] = coverage; } catch { /* unreadable */ }
  }
  return found;
}
