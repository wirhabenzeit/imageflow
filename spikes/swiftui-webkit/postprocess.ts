// Turns the shell's per-page WKWebView.createPDF output into a print PDF, as desktop/export.ts's printBook does after
// Chromium's printToPDF:
//  1. each page, drawn by WebKit in 96-dpi CSS pixels, is scaled onto a page of the format's exact size in points, with
//     MediaBox, CropBox, BleedBox and the TrimBox of its side (trimBox / coverTrimBox, src/format.ts and src/cover.ts);
//  2. the opaque RGB photos WebKit decoded into FlateDecode bitmaps get the shell's JPEG renditions back, one object per
//     photo (replaceImages), or are encoded again as JPEG (#519);
//  3. every page goes through export.ts's preflight (fonts, Type 3, transparency), and its image count is compared with
//     the photos the page placed (the offscreen-WebKit blank-image trap, #519).
//
//   node spikes/swiftui-webkit/run.mjs postprocess <dump folder> <out.pdf>
// reads <dump>/book.json (bundled fonts) and <dump>/export/{status.json,page-N.pdf}, written by the shell.
import { readdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import { createHash } from 'node:crypto';
import sharp from 'sharp';
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, PDFRef } from 'pdf-lib';
import type { PDFObject } from 'pdf-lib';
import { formatSchema, pdfPoints, resolveFormat, trimBox } from '../../src/format';
import { coverTrimBox, printSpecificationSchema, resolveCover } from '../../src/cover';
import { parseDocument } from '../../src/project';
import type { RenderStatus } from '../../src/desktop';

const name = PDFName.of;
type Ready = Extract<RenderStatus, { state: 'ready' }>;
type ShellExport = { surface: 'interior' | 'cover'; status: Ready; pages: { images: number; rect: { width: number; height: number } }[]; webkitMs: number;
  // Gradients the shell drew as PNGs, and those it could not and WebKit prints opaque (Flatten.swift).
  gradients?: { flattened: number; unhandled: string[] } | null };

// desktop/export.ts, unchanged.
function preflightPage(page: PDFDict, resources: PDFDict | undefined, fontNames: string[], forbidTransparency: boolean) {
  const visited = new Set<PDFObject>();
  const errors = new Set<string>();
  function walk(object: PDFObject | undefined) {
    if (!object || visited.has(object)) return;
    visited.add(object);
    if (object instanceof PDFArray) {
      for (let i = 0; i < object.size(); i++) walk(object.lookup(i));
      return;
    }
    const dict = object instanceof PDFRawStream ? object.dict : object;
    if (!(dict instanceof PDFDict)) return;
    const value = (key: string) => dict.get(name(key));
    if (value('Type') === name('Font')) {
      const font = (value('BaseFont')?.toString() ?? '/unnamed').slice(1).replace(/^[A-Z]{6}\+/, '');
      if (value('Subtype') === name('Type3')) errors.add('Type 3 font ' + font);
      else if (!fontNames.includes(font)) errors.add('font outside the template bundle: ' + font);
      const descriptor = dict.lookup(name('FontDescriptor'));
      if (value('Subtype') !== name('Type0') && value('Subtype') !== name('Type3') &&
          (!(descriptor instanceof PDFDict) || !['FontFile', 'FontFile2', 'FontFile3'].some((key) => descriptor.has(name(key))))) {
        errors.add('unembedded font ' + font);
      }
    }
    if (forbidTransparency && (value('S') === name('Transparency') ||
        (value('SMask') !== undefined && value('SMask') !== name('None')) ||
        (value('BM') !== undefined && value('BM') !== name('Normal') && value('BM') !== name('Compatible')) ||
        ['CA', 'ca'].some((key) => {
          const alpha = value(key);
          return alpha instanceof PDFNumber && alpha.asNumber() < 1;
        }))) errors.add('transparency is forbidden by the format');
    for (const key of dict.keys()) walk(dict.lookup(key));
  }
  walk(resources);
  walk(page.lookup(name('Group')));
  return [...errors];
}

/** Image objects in a one-page PDF (WebKit puts some in patterns, not only in the page's XObjects). */
function imageCount(pdf: PDFDocument) {
  let count = 0;
  for (const [, object] of pdf.context.enumerateIndirectObjects()) {
    if (object instanceof PDFRawStream && object.dict.get(name('Subtype')) === name('Image') && !object.dict.get(name('ImageMask'))) count++;
  }
  return count;
}

function isFlate(filter: PDFObject | undefined) {
  return filter === name('FlateDecode') || (filter instanceof PDFArray && filter.size() === 1 && filter.get(0) === name('FlateDecode'));
}

// `file` is the rendition put into the PDF; `match`, the picture WebKit was given in its place (the same file, or a proxy),
// whose pixel size and pixels identify it.
type Rendition = { file: string; match: string; width: number; height: number; matchWidth: number; matchHeight: number; icc?: Buffer; thumb?: Buffer };
const thumbSize = 16;
const thumbnail = (input: Buffer, raw?: { width: number; height: number }) =>
  sharp(input, raw ? { raw: { ...raw, channels: 3 } } : undefined).resize(thumbSize, thumbSize, { fit: 'fill' }).removeAlpha().raw().toBuffer();

/** The JPEG renditions the shell served (opaque RGB only), by pixel size. */
async function readRenditions(folder: string) {
  const bySize = new Map<string, Rendition[]>();
  // WebKit passes some JPEGs through untouched: those are found by their bytes.
  const byBytes = new Map<string, Rendition>();
  const names = await readdir(folder).catch(() => [] as string[]);
  for (const name of names.filter((name) => /^\d+\.jpg$/.test(name))) {
    const file = join(folder, name);
    const proxy = name.replace('.jpg', '.proxy.jpg');
    const match = names.includes(proxy) ? join(folder, proxy) : file;
    const meta = await sharp(file).metadata();
    if (meta.format !== 'jpeg' || meta.channels !== 3 || !meta.width || !meta.height || (meta.orientation ?? 1) !== 1) continue;
    const shown = match === file ? meta : await sharp(match).metadata();
    const key = shown.width + 'x' + shown.height;
    const rendition = { file, match, width: meta.width, height: meta.height, matchWidth: shown.width!, matchHeight: shown.height!, icc: meta.icc };
    bySize.set(key, [...bySize.get(key) ?? [], rendition]);
    byBytes.set(createHash('sha256').update(await readFile(match)).digest('hex'), rendition);
  }
  return { bySize, byBytes };
}

/**
 * WebKit decodes every photo and embeds its pixels as a FlateDecode bitmap (#519). Each such bitmap whose pixels match
 * a JPEG rendition the shell served (same size, near-identical 16×16 thumbnail) gets that JPEG's bytes back, tagged
 * with the JPEG's own ICC profile: Chromium's pass-through. The same rendition on several pages becomes one object.
 * Bitmaps that match nothing are encoded as JPEG again (Q92 4:4:4, WebKit's colour space kept), as #519 did.
 */
async function replaceImages(pdf: PDFDocument, { bySize, byBytes }: Awaited<ReturnType<typeof readRenditions>>, quality = 92) {
  const stats = { swapped: 0, deduplicated: 0, reencoded: 0, skipped: 0, flateBytes: 0, after: 0 };
  const canonical = new Map<string, PDFRef>();
  const replace = new Map<PDFRef, PDFRef>();
  const pending: Promise<void>[] = [];
  // The rendition's bytes in place of WebKit's image, tagged with the rendition's own ICC profile; a rendition already
  // placed on another page is pointed at instead.
  function swapIn(ref: PDFRef, dict: PDFDict, rendition: Rendition) {
    const existing = canonical.get(rendition.file);
    if (existing) {
      replace.set(ref, existing);
      stats.deduplicated++;
      return;
    }
    canonical.set(rendition.file, ref);
    pending.push(readFile(rendition.file).then((jpeg) => {
      // A proxy's rendition has more pixels: an image fills the unit square whatever its size, so the page is unchanged.
      const image = pdf.context.obj({ Type: 'XObject', Subtype: 'Image', Width: rendition.width, Height: rendition.height, BitsPerComponent: 8, Filter: 'DCTDecode' });
      if (rendition.icc) {
        const profile = pdf.context.flateStream(rendition.icc, { N: 3 });
        image.set(name('ColorSpace'), pdf.context.obj([name('ICCBased'), pdf.context.register(profile)]));
      } else {
        image.set(name('ColorSpace'), dict.get(name('ColorSpace'))!);
      }
      image.set(name('Length'), PDFNumber.of(jpeg.length));
      pdf.context.assign(ref, PDFRawStream.of(image, jpeg));
      stats.after += jpeg.length;
    }));
  }
  for (const [ref, object] of [...pdf.context.enumerateIndirectObjects()]) {
    if (!(object instanceof PDFRawStream)) continue;
    const dict = object.dict;
    if (dict.get(name('Subtype')) !== name('Image')) continue;
    if (dict.get(name('SMask')) || dict.get(name('Mask')) || dict.get(name('ImageMask'))) continue;
    if (dict.get(name('Filter')) === name('DCTDecode')) {
      const passed = byBytes.get(createHash('sha256').update(object.contents).digest('hex'));
      if (passed && passed.match !== passed.file) {
        swapIn(ref as PDFRef, dict, passed);
        stats.swapped++;
      }
      continue;
    }
    if (!isFlate(dict.get(name('Filter')))) continue;
    const width = (dict.get(name('Width')) as PDFNumber | undefined)?.asNumber();
    const height = (dict.get(name('Height')) as PDFNumber | undefined)?.asNumber();
    const bits = (dict.get(name('BitsPerComponent')) as PDFNumber | undefined)?.asNumber();
    if (!width || !height || bits !== 8 || width * height < 64 * 64) continue;
    const space = dict.lookup(name('ColorSpace'));
    let channels = 0;
    if (space === name('DeviceRGB')) channels = 3;
    else if (space instanceof PDFArray && space.get(0) === name('ICCBased')) {
      const profile = space.lookup(1);
      if (profile instanceof PDFRawStream) channels = (profile.dict.get(name('N')) as PDFNumber | undefined)?.asNumber() ?? 0;
    }
    if (channels !== 3) continue;
    // Predictors (DecodeParms) are not undone here: such a bitmap is left as WebKit wrote it.
    const raw = dict.get(name('DecodeParms')) ? undefined : inflateSync(object.contents);
    if (!raw || raw.length !== width * height * 3) { stats.skipped++; continue; }
    stats.flateBytes += object.contents.length;

    let best: { rendition: Rendition; difference: number } | undefined;
    const candidates = bySize.get(width + 'x' + height) ?? [];
    if (candidates.length) {
      const mine = await thumbnail(raw, { width, height });
      for (const rendition of candidates) {
        rendition.thumb ??= await thumbnail(await readFile(rendition.match));
        let sum = 0;
        for (let i = 0; i < mine.length; i++) sum += Math.abs(mine[i] - rendition.thumb[i]);
        const difference = sum / mine.length;
        if (!best || difference < best.difference) best = { rendition, difference };
      }
    }
    // Mean difference per channel of the thumbnails, out of 255: colour management alone stays well under this.
    if (best && best.difference < 10) {
      swapIn(ref as PDFRef, dict, best.rendition);
      stats.swapped++;
      continue;
    }
    const jpeg = await sharp(raw, { raw: { width, height, channels: 3 } })
      .jpeg({ quality, chromaSubsampling: '4:4:4', mozjpeg: false }).toBuffer();
    const replaced = dict.clone(pdf.context);
    replaced.set(name('Filter'), name('DCTDecode'));
    replaced.set(name('Length'), PDFNumber.of(jpeg.length));
    pdf.context.assign(ref as PDFRef, PDFRawStream.of(replaced, jpeg));
    stats.reencoded++;
    stats.after += jpeg.length;
  }
  await Promise.all(pending);
  // Identical images on several pages (each page came from its own PDF), whatever their encoding: one object.
  const seen = new Map<string, PDFRef>();
  for (const [ref, object] of pdf.context.enumerateIndirectObjects()) {
    if (!(object instanceof PDFRawStream) || object.dict.get(name('Subtype')) !== name('Image') || replace.has(ref as PDFRef)) continue;
    const key = createHash('sha256').update(object.contents).update(String(object.dict.get(name('Width'))) + 'x' + String(object.dict.get(name('Height')))).digest('hex');
    const first = seen.get(key);
    if (first) { replace.set(ref as PDFRef, first); stats.deduplicated++; } else seen.set(key, ref as PDFRef);
  }
  // Point every use of a duplicate at the one object, then drop the duplicates.
  if (replace.size) {
    const swap = (value: PDFObject | undefined) => (value instanceof PDFRef && replace.get(value)) || undefined;
    for (const [, object] of pdf.context.enumerateIndirectObjects()) {
      const dict = object instanceof PDFRawStream ? object.dict : object;
      const visit = (container: PDFObject) => {
        if (container instanceof PDFDict) {
          for (const [key, value] of container.entries()) {
            const target = swap(value);
            if (target) container.set(key, target); else if (value instanceof PDFDict || value instanceof PDFArray) visit(value);
          }
        } else if (container instanceof PDFArray) {
          for (let i = 0; i < container.size(); i++) {
            const value = container.get(i);
            const target = swap(value);
            if (target) container.set(i, target); else if (value instanceof PDFDict || value instanceof PDFArray) visit(value);
          }
        }
      };
      visit(dict);
    }
    for (const ref of replace.keys()) pdf.context.delete(ref);
  }
  return stats;
}

const [dump, outFile] = process.argv.slice(2);
if (!dump || !outFile) throw new Error('Usage: postprocess <dump folder> <out.pdf>');
const started = performance.now();
const { fonts } = JSON.parse(await readFile(join(dump, 'book.json'), 'utf8')) as { fonts: string[] };
const shell = JSON.parse(await readFile(join(dump, 'export', 'status.json'), 'utf8')) as ShellExport;
const { status } = shell;

// Sizes and boxes as printBook works them out.
const format = parseDocument(formatSchema, status.template.format, 'Print format');
const resolved = resolveFormat(format);
const cover = shell.surface === 'cover' ? resolveCover(parseDocument(printSpecificationSchema,
  { interior: format, cover: status.template.coverFormats?.[status.template.formatId] }, 'Cover print specification'), status.pages) : undefined;
if (cover && cover.status !== 'ready') throw new Error('The cover dimensions cannot be resolved for export.');
const outputWidth = cover ? cover.geometry.sheet.width : resolved.outputWidth;
const height = cover ? cover.geometry.sheet.height : resolved.height;
const output = cover?.geometry.output ?? format.output;
const widthPt = pdfPoints(outputWidth), heightPt = pdfPoints(height);
const expectedPages = cover ? 1 : status.units.length;
if (shell.pages.length !== expectedPages) throw new Error(`WebKit produced ${shell.pages.length} pages; the book has ${expectedPages}.`);

const pdf = await PDFDocument.create({ updateMetadata: false });
const issues: string[] = (shell.gradients?.unhandled ?? []).map((what) => 'A gradient with transparency that WebKit prints opaque: ' + what + '.');
let scale = { x: 0, y: 0 };
for (const [index, info] of shell.pages.entries()) {
  const where = cover ? 'Cover' : status.units[index].where;
  const source = await PDFDocument.load(await readFile(join(dump, 'export', `page-${index + 1}.pdf`)), { updateMetadata: false });
  if (source.getPageCount() !== 1) throw new Error(`WebKit's page ${index + 1} has ${source.getPageCount()} pages.`);
  const [sourcePage] = source.getPages();
  const images = imageCount(source);
  if (images < info.images) issues.push(`${where} · WebKit drew ${images} of the ${info.images} pictures on the page.`);
  const box = sourcePage.getMediaBox();
  scale = { x: widthPt / box.width, y: heightPt / box.height };
  const [embedded] = await pdf.embedPdf(source, [0]);
  const page = pdf.addPage([widthPt, heightPt]);
  page.drawPage(embedded, { x: 0, y: 0, width: widthPt, height: heightPt });
  const trim = cover ? coverTrimBox(cover) : trimBox(resolved, status.units[index].side);
  page.setMediaBox(0, 0, widthPt, heightPt);
  page.setCropBox(0, 0, widthPt, heightPt);
  page.setBleedBox(0, 0, widthPt, heightPt);
  page.setTrimBox(pdfPoints(trim.x), pdfPoints(trim.y), pdfPoints(trim.width), pdfPoints(trim.height));
}
const images = await replaceImages(pdf, await readRenditions(join(dump, 'export', 'renditions')));
// Preflight the finished pages: the fonts and images WebKit embedded now sit in each page's form XObject.
for (const [index, page] of pdf.getPages().entries()) {
  const where = cover ? 'Cover' : status.units[index].where;
  for (const issue of preflightPage(page.node, page.node.Resources(), fonts, output.transparency === 'forbid')) {
    issues.push(where + ' · ' + issue[0].toUpperCase() + issue.slice(1) + '.');
  }
}
const bytes = await pdf.save({ useObjectStreams: true });
const limit = output.maxFileSize;
if (limit && bytes.length > limit) issues.push(`The PDF is ${Math.ceil(bytes.length / 1e6)} MB; the format allows ${Math.floor(limit / 1e6)} MB.`);
await writeFile(outFile, bytes);
const report = {
  pdf: outFile, pages: pdf.getPageCount(), sizePt: [+widthPt.toFixed(2), +heightPt.toFixed(2)], scaleFromWebKit: [+scale.x.toFixed(5), +scale.y.toFixed(5)],
  bytes: bytes.length, images, gradientsFlattened: shell.gradients?.flattened ?? 0,
  webkitMs: Math.round(shell.webkitMs), postprocessMs: Math.round(performance.now() - started),
  renderErrors: status.errors.map((issue) => issue.message), preflight: issues,
};
console.log(JSON.stringify(report, null, 2));
