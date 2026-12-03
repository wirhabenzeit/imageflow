import { stat } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import type { AppIntegration } from './integration';

/**
 * Obsidian keeps its notes as Markdown files in a folder, its vault, recognised by the `.obsidian` folder of settings at
 * its top. A note in one is written in Obsidian's dialect (src/dialects/obsidian.ts) and is offered Open in Obsidian,
 * which hands its path to Obsidian's own URL scheme. This file and the dialect are all the app knows of Obsidian.
 */
const remembered = new Map<string, { vault: string | undefined; until: number }>();
// A folder that becomes a vault, or stops being one, is noticed again after this long.
const remember = 60_000;

/**
 * The vault folder a file is in, or undefined. Tests whether `.obsidian` exists in each folder above the file, nearest
 * first, and nothing else: no folder is listed and no file read (ADR 0005, revised for ADR 0015).
 */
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

export const obsidian: AppIntegration = {
  id: 'obsidian',
  label: 'Obsidian',
  dialect: 'obsidian',
  extensions: ['.md', '.markdown'],
  claims: async (file) => await obsidianVault(file) !== undefined,
  async open(file) {
    // Electron is loaded here so that the rest of this file runs without it, as in the unit tests.
    try { await (await import('electron')).shell.openExternal(obsidianURL(file)); }
    catch { throw new Error('Obsidian could not be opened. Is it installed?'); }
  },
};
