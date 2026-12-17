// Randomized text-flow chains under book-like styles that scripts/check-flow.mjs does not cover: paragraphs with a
// bottom margin (the starter's `.reading p { margin: 0 0 .65em }`), two columns, justified hyphenated text, and heads
// that span the columns. Same checks as check-flow (content kept, no clipped box, orphan/widow/heading rules), plus the
// flow's own verdicts (`unresolved`, `failed`): each empties a box.
//
// `stressPage` runs in the page (serialized by flow-check.mjs); `stressContent` builds that page.
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { build } from 'esbuild';

export async function stressContent(root) {
  const { outputFiles } = await build({
    stdin: {
      contents: "export { flow } from './src/text-flow.js'; export { markdownToHtml } from './src/markdown.ts';",
      resolveDir: root,
    },
    bundle: true, write: false, format: 'iife', globalName: 'ImageFlowTest',
  });
  const css = await readFile(join(root, 'tests/fixtures/field-notes/template/styles.css'), 'utf8');
  const fontRules = css.slice(0, css.indexOf('.field-notes'));
  const fonts = await Promise.all([...fontRules.matchAll(/url\("\.\/fonts\/([^"]+)"\)/g)].map(async ([url, file]) => [
    url, 'url(data:font/woff2;base64,' + (await readFile(join(root, 'tests/fixtures/field-notes/template/fonts', file))).toString('base64') + ')',
  ]));
  const faces = fonts.reduce((text, [url, data]) => text.replace(url, data), fontRules);
  const style = `<style>
    ${faces}
    .host { position: relative; }
    .box { position: absolute; overflow: hidden; font: 10.5pt/1.5 "Field Serif"; overflow-wrap: break-word; column-gap: 6mm; }
    .box p { margin: 0; orphans: 2; widows: 2; }
    .box h1 { font: 600 20pt/1.15 "Field Serif"; margin: 0 0 4mm; break-after: avoid; }
    .box h2 { font: 500 9pt/1.3 "Field Sans"; letter-spacing: .1em; text-transform: uppercase; margin: 5mm 0 2mm; break-after: avoid; }
    .box h3 { font: italic 400 11pt "Field Serif"; margin: 4mm 0 1mm; break-after: avoid; }
    .box > :first-child { margin-top: 0; }
    .box ul, .box ol { margin: 1.5mm 0; padding-left: 1.3em; }
    .box li { orphans: 2; widows: 2; }
    .box li.cont { list-style: none; }
    .box blockquote { margin: 3mm 0 3mm 1.2em; font-style: italic; }
    /* The starter's reading text. */
    .box.margins p, .box.margins :is(ul, ol) { margin: 0 0 .65em; }
    .box.margins h2 { margin: 0 0 3mm; }
    .box.justify { text-align: justify; hyphens: auto; }
    .box.justify p.split { text-align-last: justify; }
    .box.span h2 { column-span: all; }
  </style>`;
  return { style, script: outputFiles[0].text, source: await readFile(join(root, 'scripts/fixtures/flow.md'), 'utf8') };
}

// Runs in the page.
export async function stressPage({ source, variants, trials }) {
  await Promise.all([...document.fonts].map((font) => font.load()));
  const { flow, markdownToHtml } = ImageFlowTest;
  const html = markdownToHtml(source);
  const original = document.createElement('template');
  original.innerHTML = html;
  const strip = (text) => text.replace(/\s+/g, '');
  const report = {};
  const range = document.createRange();
  function charsOutside(box) {
    const b = box.getBoundingClientRect();
    const walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      for (let i = 0; i < node.data.length; i++) {
        if (!/\S/.test(node.data[i])) continue;
        range.setStart(node, i);
        range.setEnd(node, i + 1);
        const r = [...range.getClientRects()].find((rect) => rect.height > 0);
        // Below the box or past its far edge, where text overflows to; a tall glyph may rise above the box's top.
        if (r && (r.right > b.right + 0.5 || r.bottom > b.bottom + 0.5)) { globalThis.CLIP ??= { ch: node.data[i], parent: node.parentElement.tagName + '.' + node.parentElement.className, r: [r.left - b.left, r.top - b.top, r.right - b.right, r.bottom - b.bottom].map(Math.round), box: [b.width, b.height].map(Math.round) }; return true; }
      }
    }
    return false;
  }
  for (const variant of variants) {
    let seed = 42;
    const random = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 2 ** 32);
    const issues = {};
    const add = (issue) => { issues[issue] = (issues[issue] ?? 0) + 1; };
    let placed = 0;
    const started = performance.now();
    for (let trial = 0; trial < trials; trial++) {
      document.body.replaceChildren();
      document.documentElement.lang = 'en';
      const boxes = Array.from({ length: 6 }, () => {
        const width = 50 + random() * 110;
        const height = 25 + random() * 155;
        const host = document.createElement('div');
        host.className = 'host';
        host.style.height = height + 4 + 'mm';
        const box = document.createElement('div');
        box.className = 'box ' + variant.className;
        if (variant.columns && width > 90) box.dataset.columns = String(variant.columns);
        Object.assign(box.style, { left: '0', top: '0', width: width + 'mm', height: height + 'mm' });
        host.append(box);
        document.body.append(host);
        return box;
      });
      const result = flow.run(html, boxes, 'columns');
      const flowed = boxes.map((box) => box.textContent).join('') + result.overflowText;
      if (strip(flowed) !== strip(original.content.textContent)) add('content changed');
      // Clipped: a character outside its box. Checked character by character, not by the scroll size, which WebKit
      // overstates (an empty overflow column after the last block's margin): that is counted on its own.
      if (boxes.some(charsOutside)) add('clipped box');
      if (boxes.some((box) => box.scrollHeight > box.clientHeight + 1 || box.scrollWidth > box.clientWidth + 1)) add('scroll size past the box');
      for (const r of result.results) {
        if (r.unresolved) add('unresolved (box emptied)');
        if (r.failed) add('failed (box emptied)');
      }
      // A box left empty while the text goes on after it.
      boxes.forEach((box, i) => { if (!/\S/.test(box.textContent) && boxes.slice(i + 1).some((b) => /\S/.test(b.textContent))) add('empty box mid-chain'); });
      for (const v of boxes.flatMap((box, index) => index < boxes.length - 1 || result.overflowText ? flow.ruleViolations(box) : [])) add(v);
      placed += boxes.reduce((sum, box) => sum + strip(box.textContent).length, 0);
    }
    report[variant.name] = { issues, placed, ms: Math.round(performance.now() - started), clip: globalThis.CLIP };
    globalThis.CLIP = undefined;
  }
  return report;
}
