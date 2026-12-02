import { lstat, readdir, realpath, stat } from 'node:fs/promises';
import { dirname, extname, join } from 'node:path';
import { obsidianVault } from './obsidian';

// Entries looked at in a vault at most: one far larger is not searched through for a note.
const vaultLimit = 20_000;

/**
 * Where a linked original that is missing at its path went, if it was renamed or moved by an app such as Obsidian
 * (ADR 0005, revised): the one file with the same inode and extension, in its folder or, for a file in an Obsidian
 * vault, anywhere in the vault. A rename keeps a file's inode, and APFS does not give a number to another file again.
 * A rename that changes only the name's case, which a case-insensitive volume still finds at the old path, is the
 * file's real path. Only files on the volume of the folder looked in count, as inodes are numbered per volume.
 * `observation` is the stamp last read from the original (desktop/file-stamp.ts), which starts with its inode.
 * `caseOnly`: only such a rename is followed, for an original that is not approved at its path (as one renamed so is
 * not): one never approved is not found anywhere else. Undefined where there is none, or more than one.
 */
export async function renamedOriginal(path: string, observation: string | undefined, caseOnly = false): Promise<string | undefined> {
  const inode = /^(\d+):/.exec(observation ?? '')?.[1];
  if (!inode || inode === '0') return;
  const extension = extname(path).toLowerCase();
  const fold = (name: string) => name.normalize('NFC').toLowerCase();
  const actual = await realpath(path).catch(() => undefined);
  if (actual) {
    const info = await lstat(actual, { bigint: true }).catch(() => undefined);
    return actual !== path && fold(actual) === fold(path) && info?.isFile() && String(info.ino) === inode ? actual : undefined;
  }
  if (caseOnly) return;
  let device: bigint | undefined;
  const matches = async (candidate: string) => {
    if (candidate === path || extname(candidate).toLowerCase() !== extension) return false;
    const info = await lstat(candidate, { bigint: true }).catch(() => undefined);
    return !!info?.isFile() && String(info.ino) === inode && info.dev === device;
  };
  const folder = dirname(path);
  device = await stat(folder, { bigint: true }).then((info) => info.dev, () => undefined);
  const near = await readdir(folder).catch(() => [] as string[]);
  const here = [];
  for (const name of near) if (await matches(join(folder, name))) here.push(join(folder, name));
  if (here.length) return here.length === 1 ? here[0] : undefined;
  // Moved to another folder of its vault. The vault is found from the folder, which an Obsidian move leaves in place.
  const vault = await obsidianVault(path);
  if (!vault) return;
  device = await stat(vault, { bigint: true }).then((info) => info.dev, () => undefined);
  if (device === undefined) return;
  const found: string[] = [];
  let looked = 0;
  const walk = async (directory: string): Promise<void> => {
    const entries = await readdir(directory, { withFileTypes: true }).catch(() => []);
    for (const entry of entries) {
      if (++looked > vaultLimit || found.length > 1) return;
      // Obsidian's own folders, its trash among them, and other hidden ones hold no notes of the vault.
      if (entry.name.startsWith('.')) continue;
      const candidate = join(directory, entry.name);
      if (entry.isDirectory()) await walk(candidate);
      // The original's own folder was looked through already.
      else if (directory !== folder && entry.isFile() && await matches(candidate)) found.push(candidate);
    }
  };
  await walk(vault);
  return found.length === 1 && looked <= vaultLimit ? found[0] : undefined;
}
