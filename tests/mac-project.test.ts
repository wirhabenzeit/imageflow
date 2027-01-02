import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// What mac/ImageFlow.xcodeproj says of the app, without building it: this runs in CI, which has no Mac. mac/checks/release.mjs and mac/checks/archive.mjs look at the built app.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { extensionId, extensions, helperId, helperSuffixes, identity } = await load('mac/identity.mjs');
const { writeDependencies } = await load('mac/dependencies.mjs');
const { updatePublicKey } = await load('mac/update-key.mjs');
const { version } = JSON.parse(await readFile('package.json', 'utf8'));
const project = await readFile('mac/ImageFlow.xcodeproj/project.pbxproj', 'utf8');

type Settings = Record<string, string>;
/** The settings of a file and of what it includes, over those before it. Of Xcode's rules only the ones that mac/Config uses. */
async function settings(name: string, before: Settings = {}): Promise<Settings> {
  const own = { ...before };
  for (const line of (await readFile(join('mac/Config', name), 'utf8')).split('\n')) {
    const included = /^#include "(.+)"$/.exec(line)?.[1], [, key, value] = /^(\w+) =\s*(.*?)\s*(?:\/\/.*)?$/.exec(line) ?? [];
    if (included) Object.assign(own, await settings(included, own));
    else if (key !== undefined) own[key] = value!.replaceAll('$(inherited)', before[key] ?? '');
  }
  return own;
}
function expanded(text: string, values: Settings): string {
  for (let next = text; ; text = next) {
    next = text.replace(/\$\((\w+)(:c99extidentifier)?\)/g, (_, key: string, identifier?: string) => identifier ? values[key]!.replace(/\W/g, '_') : values[key] ?? '');
    if (next === text) return text;
  }
}

/** A property list, with the settings in it. */
async function plist(path: string, values: Settings): Promise<Record<string, unknown>> {
  const text = (await readFile(path, 'utf8')).replace(/<!--[\s\S]*?-->/g, '').replace('IMAGEFLOW_TYPE_DECLARATIONS', values.IMAGEFLOW_TYPE_DECLARATIONS ?? '');
  const tokens = [...text.slice(text.indexOf('<dict>')).matchAll(/<(dict|array|\/dict|\/array|true\/|false\/)>|<(key|string|integer)>([^<]*)<\/\2>/g)];
  const read = (): unknown => {
    const [, tag, kind, value] = tokens.shift()!;
    if (kind) return kind === 'integer' ? Number(value) : expanded(value!, values);
    if (tag === 'true/' || tag === 'false/') return tag === 'true/';
    if (tag === 'array') { const list: unknown[] = []; while (tokens[0]![1] !== '/array') list.push(read()); tokens.shift(); return list; }
    const own: Record<string, unknown> = {};
    while (tokens[0]![1] !== '/dict') { const key = read() as string; own[key] = read(); }
    tokens.shift();
    return own;
  };
  return read() as Record<string, unknown>;
}

const configurations = [['Debug', 'development'], ['Profile', 'development'], ['Release', 'release']] as const;

test('the project says of each build what the signing and the checks hold it to', async () => {
  for (const [name, kind] of configurations) {
    const values = await settings(name + '.xcconfig'), info = await plist('mac/Info.plist', values), wanted = identity(kind, version);
    for (const [key, value] of Object.entries(wanted)) assert.deepEqual(info[key], value, name + ': ' + key);
    assert.equal(info.SUPublicEDKey, updatePublicKey(kind, {}), name + ': the key of the updates');
    assert.ok(!JSON.stringify(info).includes('IMAGEFLOW_'), name);
  }
  assert.throws(() => identity('debug', version), /Choose development or release/);
});

test('a build of a checkout never owns the documents of the user', async () => {
  for (const [name, kind] of configurations) {
    const info = await plist('mac/Info.plist', await settings(name + '.xcconfig')) as { CFBundleDocumentTypes: { LSHandlerRank: string }[]; UTExportedTypeDeclarations?: unknown };
    assert.deepEqual(info.CFBundleDocumentTypes.map((type) => type.LSHandlerRank), Array(2).fill(kind === 'release' ? 'Owner' : 'Alternate'), name);
    assert.equal(!!info.UTExportedTypeDeclarations, kind === 'release', name);
  }
  // Xcode tells Launch Services of what it builds, a release build too, and the scheme takes that back.
  const scheme = await readFile('mac/ImageFlow.xcodeproj/xcshareddata/xcschemes/ImageFlow.xcscheme', 'utf8');
  assert.match(scheme, /<PostActions>[\s\S]*\$CONFIGURATION&quot; = Release[\s\S]*lsregister -u[\s\S]*<\/PostActions>\s*<BuildActionEntries>/);
});

test('each helper app and extension has an ID and the version of the app', async () => {
  for (const [name, kind] of configurations) {
    const app = await settings(name + '.xcconfig'), wanted = identity(kind, version);
    const parts = [...helperSuffixes.map((suffix: string) => ['ImageFlow Helper' + suffix, 'CEFHelper.xcconfig', 'mac/Sources/Editor/CEF/Helper-Info.plist', helperId(wanted.CFBundleIdentifier, suffix)]),
      ...extensions.map((one: { name: string }) => { const folder = one.name.replace('ImageFlow', '') + 'Extension'; return [one.name, folder + '.xcconfig', `mac/Sources/${folder}/Info.plist`, extensionId(wanted.CFBundleIdentifier, one)]; })];
    for (const [target, config, file, id] of parts) {
      assert.match(project, new RegExp(`isa = PBXNativeTarget;[^}]*name = "?${target.replace(/[()]/g, '\\$&')}"?;`), target);
      const info = await plist(file, { ...await settings(config, app), TARGET_NAME: target });
      assert.deepEqual([info.CFBundleIdentifier, info.CFBundleShortVersionString, info.CFBundleVersion, info.CFBundleName, info.LSMinimumSystemVersion],
        [id, wanted.CFBundleShortVersionString, wanted.CFBundleVersion, target, '15.0'], name + ': ' + target);
    }
  }
});

test('an unchanged build runs no script: each phase names what it makes, and lists what it read', async () => {
  const phases = [...project.matchAll(/\{\s*isa = PBXShellScriptBuildPhase;([\s\S]*?)\n\t\t\};/g)].map(([, text]) => text!), script = await readFile('mac/bundle.sh', 'utf8');
  assert.equal(phases.length, 7);
  for (const phase of phases) {
    const name = /name = "?([^";]+)/.exec(phase)![1]!, step = /bundle\.sh\\" ([\w-]+)/.exec(phase)![1]!;
    assert.doesNotMatch(phase, /alwaysOutOfDate/, name);
    assert.match(phase, /inputPaths = \(\s*"\$\(SRCROOT\)\/bundle\.sh"/, name);
    assert.match(phase, /outputPaths = \(\s*"/, name);
    // What is downloaded depends on that script alone, which has the versions and the checksums.
    assert.equal(/dependencyFile = /.test(phase), step !== 'sdk', name);
    assert.ok(script.includes('\n    ' + step + ')'), step);
  }
});

test('the list of what a script phase read has every file and folder, as a makefile writes them', async () => {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-list-'))), list = join(folder, 'list.d');
  try {
    await mkdir(join(folder, 'in/a folder'), { recursive: true });
    for (const name of ['in/a folder/#1 $x.ts', 'in/.DS_Store', 'one']) await writeFile(join(folder, name), '');
    await writeDependencies(list, [join(folder, 'in'), join(folder, 'one'), join(folder, 'one'), join(folder, 'not there')]);
    const [first, ...files] = (await readFile(list, 'utf8')).trimEnd().split(' \\\n  ');
    assert.equal(first, 'dependencies:');
    assert.deepEqual(files.filter((path) => path.startsWith(folder)), ['in', 'in/a\\ folder', 'in/a\\ folder/\\#1\\ $$x.ts', 'not\\ there', 'one'].map((path) => folder + '/' + path));
    assert.ok(files.includes((await realpath(process.execPath)).replaceAll(' ', '\\ ')), 'and Node');
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('every file of mac/Config is used', async () => {
  const all = await Promise.all((await readdir('mac/Config')).map(async (name) => [name, await readFile('mac/Config/' + name, 'utf8')] as const));
  for (const [name] of all) assert.ok(project.includes('path = ' + name) || all.some(([, text]) => text.includes(`#include "${name}"`)), name);
});
