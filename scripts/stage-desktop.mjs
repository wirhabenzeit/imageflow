import { cp, mkdir, rm, writeFile } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';
import metadata from '../package.json' with { type: 'json' };
import { buildMcp } from './build-mcp.mjs';
import { buildCloudKit, buildMacHeader, buildPhotos } from './build-mac-header.mjs';
import { writeNotices } from './generate-notices.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export const desktop = join(root, '.build', 'desktop');
const platform = '@esbuild/' + process.platform + '-' + process.arch;
export const esbuildBinary = join(root, 'node_modules', platform, 'bin', 'esbuild');
export const sample = join(root, 'sample');
export const lightroomPlugin = join(root, 'resources', 'ImageFlow.lrplugin');
const platformTag = process.platform + '-' + process.arch;
const photoDependencies = [
  'sharp', 'semver', 'detect-libc', '@img/colour', '@img/sharp-' + platformTag, '@img/sharp-libvips-' + platformTag,
];

// esbuild options for the main process and preload; scripts/dev.mjs rebuilds them in watch mode.
export const mainBuild = (destination = desktop, updateTest = null) => ({
  define: { __IMAGEFLOW_UPDATE_TEST__: JSON.stringify(updateTest) },
  entryPoints: [join(root, 'desktop', 'main.ts'), join(root, 'desktop', 'preload.ts'), join(root, 'desktop', 'typecheck-worker.ts')],
  outdir: destination, outExtension: { '.js': '.cjs' }, bundle: true,
  platform: 'node', format: 'cjs', external: ['electron', 'esbuild', 'sharp', 'typescript'],
});

// `dev` stages without the Vite build; the editor then comes from the Vite dev server.
export async function stageDesktop({ packaged = false, dev = false, destination = desktop, updateTest = null, version = metadata.version } = {}) {
  await rm(destination, { recursive: true, force: true });
  await mkdir(destination, { recursive: true });
  await Promise.all([
    dev ? Promise.resolve() : cp(join(root, 'dist'), join(destination, 'dist'), { recursive: true }),
    cp(join(root, 'node_modules', 'esbuild'), join(destination, 'node_modules', 'esbuild'), { recursive: true }),
    cp(join(root, 'node_modules', 'typescript'), join(destination, 'node_modules', 'typescript'), { recursive: true }),
    cp(join(root, 'authoring'), join(destination, 'authoring-types'), { recursive: true })
      .then(() => Promise.all([
        cp(join(root, 'node_modules/@types/react'), join(destination, 'authoring-types/react-runtime'), { recursive: true }),
        cp(join(root, 'node_modules/csstype'), join(destination, 'authoring-types/csstype'), { recursive: true }),
      ])),
    ...photoDependencies.map((name) => cp(join(root, 'node_modules', name), join(destination, 'node_modules', name), { recursive: true })),
    packaged ? Promise.resolve() : cp(sample, join(destination, 'sample'), {
      recursive: true, filter: (path) => !['.imageflow', 'node_modules'].includes(basename(path)),
    }),
    packaged ? Promise.resolve() : cp(dirname(dirname(esbuildBinary)), join(destination, 'node_modules', platform), { recursive: true }),
    writeFile(join(destination, 'package.json'), JSON.stringify({
      name: 'imageflow', productName: 'ImageFlow', version, main: 'main.cjs',
    })),
    // Only what the app reads (the `docs` hook in desktop/authoring-service.ts): template API topics and examples.
    // The guide, decision records and images are on the site, not in the app.
    ...['template-api', 'examples'].map((name) => cp(join(root, 'docs', name), join(destination, 'docs', name), { recursive: true })),
    cp(join(root, 'skills'), join(destination, 'skills'), { recursive: true }),
    cp(join(root, 'resources', 'extension-icon.png'), join(destination, 'extension-icon.png')),
    // The Lightroom Classic plugin (ADR 0011): beside the app in development, Contents/Resources in a package.
    packaged ? Promise.resolve() : cp(lightroomPlugin, join(destination, 'ImageFlow.lrplugin'), { recursive: true }),
    buildMcp(join(destination, 'mcp-bridge.cjs')),
    buildMacHeader(destination),
    buildCloudKit(destination),
    buildPhotos(destination),
    build(mainBuild(destination, updateTest)),
  ]);
  // The third-party notices list what was just staged (Help → Acknowledgements). Dev mode has no renderer bundle to read.
  if (!dev) await writeNotices(destination, mainBuild(destination, updateTest));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await stageDesktop();
