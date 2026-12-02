import { stat } from 'node:fs/promises';
import { dirname, join } from 'node:path';

/**
 * Obsidian keeps its notes as Markdown files in a folder, its vault, recognised by the `.obsidian` folder of settings at
 * its top. A linked text inside one is offered Open in Obsidian, which hands its path to Obsidian's own URL scheme.
 */
const remembered = new Map<string, { vault: string | undefined; until: number }>();
// A folder that becomes a vault, or stops being one, is noticed again after this long.
const remember = 60_000;

/** The vault folder a file is in, or undefined. Looks at each folder above the file, nearest first. */
export async function obsidianVault(file: string, now = Date.now()): Promise<string | undefined> {
  const looked: string[] = [];
  let vault: string | undefined;
  for (let folder = dirname(file); ; folder = dirname(folder)) {
    const known = remembered.get(folder);
    if (known && known.until > now) { vault = known.vault; break; }
    looked.push(folder);
    if (await stat(join(folder, '.obsidian')).then((info) => info.isDirectory(), () => false)) { vault = folder; break; }
    if (dirname(folder) === folder) break;
  }
  // Every folder looked at on the way is in the vault found, or, like the folders above it, in none.
  for (const folder of looked) remembered.set(folder, { vault, until: now + remember });
  return vault;
}

/** Obsidian's URL for a file in a vault it knows: it opens the vault and the note. */
export const obsidianURL = (file: string) => 'obsidian://open?path=' + encodeURIComponent(file);

/** Forgets what was found: for tests. */
export function forgetObsidianVaults() { remembered.clear(); }
