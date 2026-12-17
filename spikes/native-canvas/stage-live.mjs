import { build } from 'esbuild';
import { readFile, readdir, symlink, mkdir } from 'node:fs/promises';
import { join } from 'node:path';
import { mainBuild } from '../../scripts/stage-desktop.mjs';

// Give only this temporary Electron instance a frameless document window.
// The production renderer, editor, IPC, and save path stay intact.
export async function stageLive(desktop, destination) {
  await mkdir(destination);
  const options = mainBuild(destination);
  for (const name of await readdir(desktop)) {
    if (!['main.cjs', 'preload.cjs', 'typecheck-worker.cjs'].includes(name)) {
      await symlink(join(desktop, name), join(destination, name));
    }
  }
  await build({ ...options, plugins: [{
    name: 'native-canvas',
    setup(builder) {
      builder.onLoad({ filter: /desktop\/main\.ts$/ }, async ({ path }) => {
        let contents = await readFile(path, 'utf8');
        for (const [original, replacement] of [
          ['const editor = new BrowserWindow({ title: bookName(folder),',
           'const editor = new BrowserWindow({ frame: false, roundedCorners: false, hasShadow: false, title: bookName(folder),'],
          ['configureMacHeader(editor);', 'editor.setMovable(false);'],
          ['function setMinimumContentSize(owner: BrowserWindow, size: unknown) {', '$& return;'],
          ['setToolbarDragRegions(owner, regions);', 'void regions;'],
        ]) {
          if (!contents.includes(original)) throw new Error('Update spike window adapter for ' + original);
          contents = contents.replace(original, replacement);
        }
        return { contents, loader: 'ts' };
      });
    },
  }] });
}
