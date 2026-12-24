import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import * as React from 'react';
import { runtimeExports } from '../src/runtime-exports';

// The Swift template compiler (mac/Sources/TemplateCompiler) holds three things that are decided here. That its bundles
// are the service's is checked by its own tests (mac/Tests/TemplateCompilerTests), where esbuild is installed.
const source = (name: string) => readFile('mac/Sources/TemplateCompiler/' + name + '.swift', 'utf8');
const list = (text: string, name: string) => {
  const body = new RegExp('static let ' + name + ' = \\[([^\\]]*)\\]').exec(text)?.[1];
  return [...(body ?? '').matchAll(/"([^"]*)"/g)].map(([, value]) => value);
};

test('the Swift template compiler gives templates the exports the service gives them', async () => {
  const modules = await source('HostModules');
  assert.deepEqual(list(modules, 'runtimeExports'), [...runtimeExports], 'src/runtime-exports.ts changed: change HostModules.swift too');
  assert.deepEqual(list(modules, 'reactExports'), Object.keys(React).filter((name) => /^[A-Za-z_$][\w$]*$/.test(name) && name !== 'default'),
    'React\'s exports changed: change HostModules.swift too');
});

test('the Swift type checker speaks the API of the installed native TypeScript', async () => {
  const pinned = JSON.parse(await readFile('package.json', 'utf8')).optionalDependencies['@typescript/typescript-darwin-arm64'];
  const version = /static let version = "([^"]*)"/.exec(await source('NativeTypeChecker'))?.[1];
  assert.equal(version, pinned, 'the native TypeScript changed: run the tests of mac/Tests/TemplateCompilerTests, which compare its findings, then change the version there');
});

test('the Swift template compiler speaks the protocol of the installed esbuild', async () => {
  const { devDependencies = {}, dependencies = {} } = JSON.parse(await readFile('package.json', 'utf8'));
  const pinned = { ...dependencies, ...devDependencies }.esbuild;
  const version = /static let version = "([^"]*)"/.exec(await source('EsbuildTemplateCompiler'))?.[1];
  assert.equal(version, pinned, 'esbuild changed: compare encodePacket, decodePacket and flagsForBuildOptions of its lib/main.js and its ' +
    'resolver with mac/Sources/TemplateCompiler, run its tests, then change the version there');
});
