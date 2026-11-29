// Scores the thumbnails experiment 10 saved (F-057): for each answer Lightroom gave, its pixel size and how much
// fine detail it holds. The detail score is the RMS difference (0–1, grey) between the picture and itself shrunk to
// 20 % and enlarged again: a picture enlarged from a small preview scores about 0.01–0.02, a sharp one 0.04 or more.
// Needs sharp: run it from a checkout with node_modules, e.g. `node spikes/lightroom-classic/thumbs.mjs [run folder]`.
import { readdir } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import sharp from 'sharp';

const root = join(homedir(), 'Documents', 'ImageFlowSpike');
const runs = process.argv[2] ? [process.argv[2]] : (await readdir(root)).filter((name) => name.startsWith('thumbs-')).sort().map((name) => join(root, name));

async function detail(file) {
  const { width, height } = await sharp(file).metadata();
  const grey = await sharp(file).greyscale().raw().toBuffer();
  const small = await sharp(file).greyscale().resize(Math.max(1, Math.round(width * 0.2))).toBuffer();
  const back = await sharp(small).resize(width, height, { fit: 'fill' }).greyscale().raw().toBuffer();
  let sum = 0;
  for (let i = 0; i < grey.length; i++) { const d = (grey[i] - back[i]) / 255; sum += d * d; }
  return { width, height, score: Math.sqrt(sum / grey.length) };
}

for (const run of runs) {
  console.log('\n## ' + run.split('/').pop() + '\n\n| Answer | Size | Detail |\n| --- | --- | --- |');
  for (const name of (await readdir(run)).filter((name) => name.endsWith('.jpg')).sort()) {
    const { width, height, score } = await detail(join(run, name));
    console.log(`| ${name} | ${width} × ${height} | ${score.toFixed(4)}${score < 0.025 ? ' (soft)' : ''} |`);
  }
}
