// Builds the modules that a future iPad app would share for iPadOS (the iOS simulator), so that nothing of AppKit gets into them unnoticed.
//   node mac/check-ios.mjs
// Which modules these are is said in mac/Package.swift alone, by the product ImageFlowPortable, whose scheme Xcode builds with the settings of the package: Swift 6, and iOS 18 at the least.
// What a build does not find is looked at first: a module that needs one outside the product, or a package, and an import that its target does not declare, also where only the Mac compiles it.
import { execFileSync, spawnSync } from 'node:child_process';
import { readdir, readFile, rm } from 'node:fs/promises';
import { join, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

export const product = 'ImageFlowPortable';

/** The targets of the product in a manifest (`swift package dump-package`): name, folder, folders left out, and the modules each declares. Throws for one that needs what is not in the product. */
export function portableTargets(manifest) {
  const names = manifest.products.find(({ name }) => name === product)?.targets;
  if (!names?.length) throw new Error('mac/Package.swift has no product ' + product + '.');
  const targets = new Map(manifest.targets.map((target) => [target.name, target]));
  return names.map((name) => {
    const target = targets.get(name);
    const uses = target.dependencies.map((dependency) => {
      const [kind] = Object.keys(dependency), [other] = dependency[kind];
      if (kind === 'product') throw new Error(`${name} needs the package ${other}, and a portable module needs none.`);
      if (!names.includes(other)) throw new Error(`${name} needs ${other}, which is not in the product ${product} (mac/Package.swift).`);
      return other;
    });
    return { name, path: target.path ?? 'Sources/' + name, exclude: target.exclude ?? [], uses };
  });
}

/** The modules of the package that Swift code imports and its target does not declare. `modules`: all that the package has. */
export function undeclaredImports(code, { name, uses }, modules) {
  const imported = [...code.matchAll(/^[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*(?:(?:public|package|internal|fileprivate|private)[ \t]+)?import[ \t]+(?:(?:struct|class|enum|protocol|typealias|func|let|var)[ \t]+)?(\w+)/gm)].map(([, module]) => module);
  return [...new Set(imported)].filter((module) => modules.includes(module) && module !== name && !uses.includes(module));
}

async function sources(folder, exclude) {
  const found = [];
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    const file = join(entry.parentPath, entry.name), within = relative(folder, file);
    if (entry.isFile() && file.endsWith('.swift') && !exclude.some((one) => within === one || within.startsWith(one + sep))) found.push(file);
  }
  return found.sort();
}

async function check() {
  const mac = fileURLToPath(new URL('.', import.meta.url)), out = join(mac, '../.build/ios-check');
  const manifest = JSON.parse(execFileSync('swift', ['package', '--package-path', mac, 'dump-package'], { encoding: 'utf8', maxBuffer: 64 << 20 }));
  const targets = portableTargets(manifest), modules = manifest.targets.map(({ name }) => name), wrong = [];
  for (const target of targets) {
    for (const file of await sources(join(mac, target.path), target.exclude)) {
      for (const module of undeclaredImports(await readFile(file, 'utf8'), target, modules)) wrong.push(`${relative(join(mac, '..'), file)} imports ${module}, which ${target.name} does not declare in mac/Package.swift.`);
    }
  }
  if (wrong.length) throw new Error(wrong.join('\n'));
  // Anew each time: a module that an earlier build left there would be found although nothing builds it any more.
  await rm(out, { recursive: true, force: true });
  console.log(`iOS check: building the ${targets.length} modules of ${product}`);
  const { status } = spawnSync('xcodebuild', ['-quiet', '-project', join(mac, 'ImageFlow.xcodeproj'), '-scheme', product, '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', out,
    'ARCHS=arm64', 'CODE_SIGNING_ALLOWED=NO', 'build'], { stdio: 'inherit' });
  if (status !== 0) throw new Error(`${product} does not build for iPadOS.`);
  console.log(`All ${targets.length} modules of ${product} build for iPadOS.`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await check().catch((error) => { console.error(error.message); process.exit(1); });
