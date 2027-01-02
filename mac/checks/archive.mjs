// An archive of Xcode (Product › Archive) and `mac/build.sh --release` are the same app. Both are made here from nothing that the other made: the archive in a folder of its own, which is
// emptied first. Neither is signed, apart from the parts that Xcode signs ad hoc.
//
// Every file, folder and link of the one is in the other, with the same mode and the same bytes: the programs, the frameworks, the resources and the property lists. Of a program two
// things are left out: its UUID, which the linker makes from where the objects are too, and the bytes of its signature, which has the UUID in it. What that signature says is compared.
// So the two differ in what is beside the app alone: an archive has debug information for each of Chromium's five helpers, and mac/build.sh keeps one, as they are one program.
//
// Leaves .build/mac-archive, with the same files as .build/mac-release, for the checks of a release: node mac/checks/release.mjs --built .build/mac-archive/ImageFlow.app
// Usage: node mac/checks/archive.mjs        needs nothing built. An archive takes as long as the first build of an app
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { lstat, mkdir, readdir, readFile, readlink, rm } from 'node:fs/promises';
import { join, relative, resolve } from 'node:path';
import { bundleId, extensions, helperSuffixes } from '../identity.mjs';

const built = resolve('.build/mac-release'), made = resolve('.build/mac-archive'), xcode = resolve('.build/xcode/archive'), archive = join(xcode, 'ImageFlow.xcarchive'), log = join(xcode, 'archive.log');
const run = (command, ...args) => execFileSync(command, args, { encoding: 'utf8', maxBuffer: 1 << 28 });

/** All in a bundle, by its path: what it is, its mode, and where a link leads. */
async function contents(bundle) {
  const found = new Map(), walk = async (folder) => {
    for (const name of (await readdir(folder)).sort()) {
      const path = join(folder, name), entry = await lstat(path), mode = (entry.mode & 0o7777).toString(8);
      found.set(relative(bundle, path), entry.isSymbolicLink() ? 'link to ' + await readlink(path) : (entry.isDirectory() ? 'folder ' : 'file ') + mode);
      if (entry.isDirectory()) await walk(path);
    }
  };
  await walk(bundle);
  return found;
}

const isProgram = (bytes) => bytes.length > 32 && bytes.readUInt32LE(0) === 0xfeedfacf;
/** A program without its UUID and its signature. */
function withoutTraces(bytes) {
  for (let offset = 32, left = bytes.readUInt32LE(16); left > 0; left--) {
    const command = bytes.readUInt32LE(offset);
    if (command === 0x1b /* LC_UUID */) bytes.fill(0, offset + 8, offset + 24);
    if (command === 0x1d /* LC_CODE_SIGNATURE */) { const start = bytes.readUInt32LE(offset + 8); bytes.fill(0, start, start + bytes.readUInt32LE(offset + 12)); }
    offset += bytes.readUInt32LE(offset + 4);
  }
  return bytes;
}
/** What the signature of a program says: whose it is, how it is made and what it allows. */
function signature(path) {
  const { stdout, stderr } = spawnSync('codesign', ['-d', '-vv', '--entitlements', '-', '--xml', path], { encoding: 'utf8' });
  return stderr.split('\n').filter((line) => /^(Identifier|Format|Signature|TeamIdentifier|Authority|Runtime Version|Sealed Resources|Info\.plist)|^CodeDirectory/.test(line)).join('\n') + '\n' + stdout;
}

async function compare(one, other) {
  const [first, second] = await Promise.all([contents(one), contents(other)]), programs = [], files = [...first].filter(([, what]) => what.startsWith('file ')).map(([path]) => path);
  assert.deepEqual(Object.fromEntries(first), Object.fromEntries(second), 'They have not the same files, folders and links');
  for (const path of files) {
    let [a, b] = await Promise.all([one, other].map((bundle) => readFile(join(bundle, path))));
    if (isProgram(a) && isProgram(b)) {
      programs.push(path);
      assert.equal(signature(join(one, path)), signature(join(other, path)), 'The signature of ' + path);
      [a, b] = [withoutTraces(a), withoutTraces(b)];
    }
    assert.ok(a.equals(b), path + ' is not the same: ' + join(one, path) + ', ' + join(other, path));
  }
  return { files: files.length, programs };
}

// The app itself is unsigned in both, and has the key of releases: a throwaway one is not in the project.
execFileSync('bash', ['mac/build.sh', '--release'], { stdio: 'inherit', env: { ...process.env, SPARKLE_ED_PUBLIC_KEY: '' } });
await rm(xcode, { recursive: true, force: true });
await mkdir(xcode, { recursive: true });
// As mac/build.sh: the project's own setting of the architecture does not reach the package.
const { status } = spawnSync('bash', ['-c', `exec xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -derivedDataPath "$1" -archivePath "$2" -skipPackagePluginValidation -skipMacroValidation \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO archive > "$3" 2>&1`, 'archive', xcode, archive, log]);
assert.equal(status, 0, 'The archive could not be made: ' + log);
const app = join(archive, 'Products/Applications/ImageFlow.app'), symbols = join(archive, 'dSYMs');
assert.deepEqual(await readdir(join(archive, 'Products/Applications')), ['ImageFlow.app'], 'An archive has the app alone, and its parts within it');
assert.deepEqual((await readdir(symbols)).sort(), ['ImageFlow.app', ...helperSuffixes.map((suffix) => `ImageFlow Helper${suffix}.app`), ...extensions.map(({ name }) => name + '.appex')].map((name) => name + '.dSYM').sort());
const { files, programs } = await compare(app, join(built, 'ImageFlow.app'));
for (const program of ['Contents/MacOS/ImageFlow', 'Contents/Helpers/imageflow-mcp', ...extensions.map(({ name, path }) => `Contents/${path}/Contents/MacOS/${name}`),
  ...helperSuffixes.map((suffix) => `Contents/Frameworks/ImageFlow Helper${suffix}.app/Contents/MacOS/ImageFlow Helper${suffix}`)]) assert.ok(programs.includes(program), 'Not compared: ' + program);
console.log(`ok   an archive is the app of mac/build.sh --release: ${files} files, ${programs.length} of them programs, which differ in their UUID alone`);

// A release build that Launch Services knows would open the user's books. The scheme takes back what Xcode tells it.
const known = run('/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', '-dump').split(/^-{10,}$/m)
  .filter((entry) => new RegExp(`^identifier:\\s+${bundleId.replaceAll('.', '\\.')}$`, 'm').test(entry)).map((entry) => /^path:\s+(.*?)(?: \(0x\w+\))?$/m.exec(entry)?.[1]);
assert.deepEqual(known.filter((path) => path?.startsWith(resolve('.build') + '/')), [], 'Launch Services knows a release build of this checkout');
console.log('ok   Launch Services knows neither');

await rm(made, { recursive: true, force: true });
await mkdir(made);
for (const [from, to] of [[app, 'ImageFlow.app'], [join(symbols, 'ImageFlow.app.dSYM'), 'ImageFlow.app.dSYM'], [join(symbols, 'ImageFlow Helper.app.dSYM'), 'ImageFlow Helper.dSYM'],
  [join(symbols, 'ImageFlowThumbnail.appex.dSYM'), 'ImageFlowThumbnail.appex.dSYM'],
  [join(symbols, 'ImageFlowPreview.appex.dSYM/Contents/Resources/DWARF/ImageFlowPreview'), 'ImageFlowThumbnail.appex.dSYM/Contents/Resources/DWARF/ImageFlowPreview']]) run('cp', '-Rc', from, join(made, to));
