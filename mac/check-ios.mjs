// Compiles the modules that a future iPad app would share for iPadOS (the iOS 18 simulator), so that nothing of AppKit gets into them unnoticed.
//   node mac/check-ios.mjs
// Which files a module has and what it imports is read from mac/Package.swift. Only the list below is this file's: the modules that are meant to be portable. One that
// imports a module outside the list, or a package, fails here: add that module, or take the import out.
import { execFile, execFileSync } from 'node:child_process';
import { mkdir, readdir, rm } from 'node:fs/promises';
import { join, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

export const portable = ['ImageFlowLocations', 'ImageFlowBook', 'ImageFlowBookCore', 'ImageFlowPictures', 'ImageFlowPageChannel', 'ImageFlowTemplateCompiler', 'ImageFlowBookRules', 'ImageFlowBookDocument',
  'ImageFlowAgents', 'ImageFlowEditing', 'ImageFlowBookTemplate', 'ImageFlowBookPages', 'ImageFlowSync', 'ImageFlowSyncCloudKit', 'ImageFlowSyncSchedule', 'ImageFlowLibrary',
  'ImageFlowSyncSetup', 'ImageFlowAppSupport', 'ImageFlowUI', 'ImageFlowOpenBook', 'ImageFlowPhotosLibrary', 'ImageFlowWebPages', 'ImageFlowLegacyImport'];

/** The portable modules of a package (`swift package dump-package`), each after those it imports: name, folder, folders left out, and all modules below it. */
export function plan(manifest, names = portable) {
  const targets = new Map(manifest.targets.map((target) => [target.name, target])), below = new Map(), order = [];
  const visit = (name, from) => {
    if (below.has(name)) return below.get(name);
    const target = targets.get(name);
    if (!target) throw new Error(name + ' is no module of mac/Package.swift' + (from ? ', but ' + from + ' imports it.' : '.'));
    if (!names.includes(name)) throw new Error(from + ' imports ' + name + ', which is not in the list of portable modules (mac/check-ios.mjs).');
    const all = new Set();
    below.set(name, all);
    for (const dependency of target.dependencies) {
      const [kind] = Object.keys(dependency), [other] = dependency[kind];
      if (kind === 'product') throw new Error(name + ' imports the package ' + other + ', which this check does not build.');
      all.add(other);
      for (const deeper of visit(other, name)) all.add(deeper);
    }
    order.push({ name, path: target.path ?? 'Sources/' + name, exclude: target.exclude ?? [], uses: [...all] });
    return all;
  };
  for (const name of names) visit(name);
  return order;
}

async function sources(folder, exclude) {
  const found = [];
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    const file = join(entry.parentPath, entry.name), within = relative(folder, file);
    if (entry.isFile() && file.endsWith('.swift') && !exclude.some((one) => within === one || within.startsWith(one + sep))) found.push(file);
  }
  return found.sort();
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const mac = fileURLToPath(new URL('.', import.meta.url)), out = join(mac, '../.build/ios-check');
  const run = promisify(execFile), text = (file, args) => execFileSync(file, args, { encoding: 'utf8', maxBuffer: 64 << 20 });
  const sdk = text('xcrun', ['--sdk', 'iphonesimulator', '--show-sdk-path']).trim();
  const modules = plan(JSON.parse(text('swift', ['package', '--package-path', mac, 'dump-package'])));
  await rm(out, { recursive: true, force: true });
  for (const { name, path, exclude, uses } of modules) {
    const files = await sources(join(mac, path), exclude), folder = join(out, name);
    await mkdir(folder, { recursive: true });
    console.log(`iOS check: ${name} (${files.length} files)`);
    await run('swiftc', ['-sdk', sdk, '-target', 'arm64-apple-ios18.0-simulator', '-parse-as-library', '-whole-module-optimization', '-Onone', '-suppress-warnings', '-module-name', name,
      // One for all, as the package gives it: `package` declarations are for the modules of mac/Package.swift among themselves.
      '-package-name', 'mac',
      ...uses.flatMap((below) => ['-I', join(out, below)]), '-emit-module', '-emit-module-path', join(folder, name + '.swiftmodule'), '-emit-library', '-static', '-o', join(folder, `lib${name}.a`), ...files],
    { maxBuffer: 64 << 20 }).catch((error) => { console.error(error.stderr || error.message); process.exit(1); });
  }
  console.log(`All ${modules.length} portable modules compile for iPadOS (arm64-apple-ios18.0-simulator).`);
}
