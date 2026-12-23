import { cp, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { basename, join } from 'node:path';
import sharp from 'sharp';

/**
 * Prepares the starter sample for the unit tests that only need a real book (tests/lean-starter.ts), in `destination`.
 * Opening, syncing or copying a book hashes all its files, decodes its photos whole and bundles its template, dozens of
 * times in one test, so the size of the sample decided how long the suite took. Two things are smaller here:
 * - The photographs: 1500 px wide instead of 6000. Still larger than a preview (1400 px), which is scaled down as usual.
 * - The vendored packages (a map library of 1 MB and its declarations): modules with the same exports and nothing in
 *   them. The template is bundled with them; it is never drawn or type-checked in these tests.
 */
export async function prepareLeanStarter(root, destination) {
  const starter = join(destination, 'starter'), vendor = join(starter, 'template', 'vendor');
  await cp(join(root, 'sample', 'starter'), starter, {
    recursive: true, filter: (path) => !['.imageflow', '.imageflow-sdk', 'node_modules'].includes(basename(path)),
  });
  const { modules } = JSON.parse(await readFile(join(vendor, 'manifest.json'), 'utf8'));
  await rm(join(vendor, 'types', 'packages'), { recursive: true });
  for (const { js, css, exports } of Object.values(modules)) {
    if (css) await writeFile(join(vendor, css), '');
    if (js) await writeFile(join(vendor, js), exports.map((name) => name === 'default' ? 'export default {};\n' : `export const ${name} = () => undefined;\n`).join(''));
  }
  const photographs = join(root, 'sample', 'shared', 'photos'), small = join(destination, 'shared', 'photos');
  await mkdir(small, { recursive: true });
  await Promise.all((await readdir(photographs)).filter((name) => name.endsWith('.jpg')).map((name) =>
    sharp(join(photographs, name)).resize({ width: 1500 }).keepMetadata().jpeg({ quality: 80 }).toFile(join(small, name))));
}
