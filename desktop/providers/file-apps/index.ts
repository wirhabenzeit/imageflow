import { extname } from 'node:path';
import type { FileApp } from './file-app';
import { obsidian } from './obsidian';

export type { FileApp } from './file-app';

/** Every file app of this build. A new one is a file in this folder and an entry here. */
const fileApps: readonly FileApp[] = [obsidian];

/** The file app with an ID, as `SourceStatus.openIn` names it. */
export const fileAppById = (id: string) => fileApps.find((app) => app.id === id);

/** The app that owns a file, or undefined: the first that claims it. One that fails claims nothing. */
export async function fileAppFor(file: string): Promise<FileApp | undefined> {
  const extension = extname(file).toLowerCase();
  for (const app of fileApps) {
    if (app.extensions.includes(extension) && await app.claims(file).catch(() => false)) return app;
  }
}
