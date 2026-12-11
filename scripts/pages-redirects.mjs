import { mkdir, readdir, writeFile } from 'node:fs/promises';
import { dirname, join, relative } from 'node:path';
import { pathToFileURL } from 'node:url';

// The documentation lives at https://imageflow.uk. The old GitHub Pages address keeps serving the update feeds,
// because ImageFlow builds before 1.0.0 read them there and refuse redirects. Every documentation page there becomes
// a stub that forwards to the same page on the new site; any other address (404.html) forwards by its path.
export const origin = 'https://imageflow.uk';
const stub = (target) => `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>ImageFlow</title>
<link rel="canonical" href="${target}"><meta name="robots" content="noindex"><meta http-equiv="refresh" content="0; url=${target}">
<script>location.replace(${JSON.stringify(origin)} + location.pathname.replace(/^\\/imageflow(?=\\/|$)/, '') + location.search + location.hash)</script>
</head><body><p>ImageFlow's documentation has moved to <a href="${target}">${target}</a>.</p></body></html>
`;

async function htmlFiles(folder) {
  const entries = await readdir(folder, { withFileTypes: true });
  return (await Promise.all(entries.map((entry) => {
    const path = join(folder, entry.name);
    return entry.isDirectory() ? htmlFiles(path) : entry.name.endsWith('.html') ? [path] : [];
  }))).flat();
}

/** Writes a forwarding stub into `destination` for every page of the built site in `site`. */
export async function writeRedirects(site, destination) {
  for (const file of await htmlFiles(site)) {
    const page = relative(site, file).split('\\').join('/');
    const path = page === '404.html' ? '' : page.replace(/(^|\/)index\.html$/, '$1').replace(/\.html$/, '');
    const out = join(destination, page);
    await mkdir(dirname(out), { recursive: true });
    await writeFile(out, stub(origin + '/' + path));
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [site, destination] = process.argv.slice(2);
  if (!site || !destination) throw new Error('Usage: node scripts/pages-redirects.mjs <built site> <destination>');
  await writeRedirects(site, destination);
  console.log('Forwarding stubs for ' + site + ' written to ' + destination);
}
