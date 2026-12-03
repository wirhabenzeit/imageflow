import { lstat, readdir, realpath, stat } from 'node:fs/promises';
import { dirname, extname, join } from 'node:path';

/**
 * Where a linked original that is missing at its path went, if an app renamed it, as Obsidian renames a note's file
 * with its title (ADR 0005, revised): the one file with the same inode and extension in its folder. A rename keeps a
 * file's inode, and APFS does not give a number to another file again. A rename that changes only the name's case,
 * which a case-insensitive volume still finds at the old path, is the file's real path. Only files on the volume of
 * the folder count, as inodes are numbered per volume. The same for every linked file, whatever app it is from; one
 * moved to another folder is not followed (ADR 0015) and is located by hand.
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
  // A file moved to another folder is not looked for: nothing is searched beyond the folder of a file the user chose.
  return here.length === 1 ? here[0] : undefined;
}
