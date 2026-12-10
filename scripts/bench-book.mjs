import { cp, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { copySample } from '../desktop/sample-book.mjs';

// The benchmark book: the starter, its middle spreads repeated to `spreads` spreads. With `unique`, every photo box gets
// its own copy of the sample photo, as in a real book, so each needs its own renditions. Used by bench-render and
// soak-memory. Returns the spread, page and photo counts.
export async function benchBook(project, { spreads = 15, unique = false } = {}) {
  const root = fileURLToPath(new URL('../', import.meta.url));
  await copySample(join(root, 'sample', 'starter'), project);
  const data = JSON.parse(await readFile(join(project, 'project.json'), 'utf8'));
  const [first, ...middle] = data.spreads.slice(0, -1);
  const body = [];
  while (body.length < spreads - 2) body.push({ ...structuredClone(middle[body.length % middle.length]), id: 's' + body.length });
  data.spreads = [first, ...body, data.spreads.at(-1)];
  let photos = 4;
  if (unique) {
    const index = JSON.parse(await readFile(join(project, 'photos.json'), 'utf8'));
    photos = 0;
    // Boxes of a spread layout, and of the page layouts of a sheet shown as two pages.
    const states = (spread) => [spread, spread.pages?.left, spread.pages?.right].filter(Boolean);
    for (const spread of data.spreads) for (const box of states(spread).flatMap((state) => Object.values(state.boxes ?? {}))) {
      if (!box.photo || !index[box.photo]) continue;
      const id = 'u' + photos++;
      await cp(join(project, index[box.photo].path), join(project, 'photos', id + '.jpg'));
      index[id] = { ...index[box.photo], path: 'photos/' + id + '.jpg' };
      box.photo = id;
    }
    await writeFile(join(project, 'photos.json'), JSON.stringify(index, null, 2));
  }
  await writeFile(join(project, 'project.json'), JSON.stringify(data, null, 2));
  return { spreads: data.spreads.length, pages: 2 + body.length * 2, photos };
}

// What Playwright launches: the staged build in .build/desktop, or an installed app given as its .app bundle or its
// executable. The installed app starts with a fresh profile (`args` names it), so it has no sync backend and none of
// the user's books, settings or approvals.
export function launchTarget(app, root, args) {
  if (!app) return { executablePath: electron, args: [join(root, '.build/desktop'), ...args] };
  const executablePath = app.endsWith('.app') || app.endsWith('.app/') ? join(app, 'Contents/MacOS/ImageFlow') : app;
  return { executablePath, args };
}
