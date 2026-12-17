// Renders two PDFs of the same book with Poppler and reports, page by page, how far apart they are.
//
//   node spikes/swiftui-webkit/compare.mjs <a.pdf> <b.pdf> [dpi]
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import sharp from 'sharp';

const [a, b, dpi = '24'] = process.argv.slice(2);
const work = mkdtempSync(join(tmpdir(), 'compare-'));
try {
  execFileSync('pdftoppm', ['-r', dpi, '-png', a, join(work, 'a')]);
  execFileSync('pdftoppm', ['-r', dpi, '-png', b, join(work, 'b')]);
  const pages = readdirSync(work).filter((name) => name.startsWith('a-')).sort();
  for (const name of pages) {
    const first = await sharp(join(work, name)).removeAlpha().raw().toBuffer({ resolveWithObject: true });
    const second = await sharp(join(work, 'b' + name.slice(1))).resize(first.info.width, first.info.height, { fit: 'fill' }).removeAlpha().raw().toBuffer();
    let sum = 0, differing = 0;
    for (let i = 0; i < first.data.length; i += 3) {
      const d = Math.max(...[0, 1, 2].map((c) => Math.abs(first.data[i + c] - second[i + c])));
      sum += d;
      if (d > 48) differing++;
    }
    const pixels = first.data.length / 3;
    console.log(`page ${name.slice(2, -4).replace(/^0+/, '').padStart(3)}  mean diff ${(sum / pixels).toFixed(1).padStart(5)}  pixels off ${(100 * differing / pixels).toFixed(1).padStart(5)}%`);
  }
} finally {
  rmSync(work, { recursive: true, force: true });
}
