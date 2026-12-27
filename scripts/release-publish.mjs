import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import { run } from './verify-mac-signing.mjs';
import { releaseMetadata } from './release-metadata.mjs';
import { betaVersion } from './release-secrets.mjs';
import { appOfVersion, releaseAssets } from './release-app.mjs';

/** The final versions that are published. */
async function finalReleases(request) {
  const found = [];
  for (let page = 1; ; page++) {
    const response = await request('/releases?per_page=100&page=' + page);
    assert.equal(response.status, 200, 'Cannot determine published stable releases.');
    assert.ok(Array.isArray(response.body), 'Invalid release-list response.');
    found.push(...response.body.filter(release => release.draft === false && /^v\d+\.\d+\.\d+$/.test(release.tag_name)).map(release => release.tag_name.slice(1)));
    if (response.body.length < 100) return found;
  }
}
/** Of final versions. */
const isLater = (version, than) => version.localeCompare(than, 'en', { numeric: true }) > 0;

export async function publishRelease({ tag, version, prerelease }, request, execute = run) {
  const read = async () => JSON.parse((await execute('gh', ['release', 'view', tag, '--json', 'isDraft,url,assets'])).stdout);
  const release = await read();
  assert.equal(release.isDraft, true, 'Refusing to modify a published release.');
  // All files of the app that this version is, and none of the other: no Electron release at 1.2 or above, and no native one below.
  const has = (name) => release.assets?.some(asset => asset.name === name && asset.size > 0);
  for (const name of releaseAssets(version)) assert.ok(has(name), 'Missing release asset: ' + name);
  for (const name of releaseAssets(version, appOfVersion(version) === 'native' ? 'electron' : 'native')) assert.ok(!has(name), 'Release asset of the other app: ' + name);
  // Rehearsals and experimental prereleases continue to produce drafts only.
  if (prerelease && !betaVersion(version)) return { url: release.url, published: false };
  // A beta is GitHub's latest download only until there is a final version, and a final one only if no later one is published: 1.1.1 for older Macs does not take that
  // from 1.2.0. The version, rather than these flags, determines the updater channel.
  const finals = await finalReleases(request), betaAfterStable = prerelease && finals.length > 0, isLatest = prerelease ? !finals.length : !finals.some(other => isLater(other, version));
  await execute('gh', ['release', 'edit', tag, '--draft=false', '--prerelease=' + betaAfterStable, '--latest=' + isLatest, '--verify-tag']);
  const published = await read();
  assert.equal(published.isDraft, false, 'Release publication was not confirmed.');
  return { url: published.url, published: true };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const info = releaseMetadata({ refType: 'tag', tag: process.env.RELEASE_TAG, version: process.env.RELEASE_VERSION });
  const repo = process.env.GH_REPO;
  assert.match(repo ?? '', /^[\w.-]+\/[\w.-]+$/, 'GH_REPO must identify the release repository.');
  assert.ok(process.env.GH_TOKEN, 'GH_TOKEN is required.');
  const base = process.env.GITHUB_API_URL || 'https://api.github.com';
  const result = await publishRelease(info, async path => {
    const response = await fetch(base + '/repos/' + repo + path, {
      headers: { Accept: 'application/vnd.github+json', Authorization: 'Bearer ' + process.env.GH_TOKEN }, redirect: 'error',
    });
    return { status: response.status, body: response.status === 200 ? await response.json() : undefined };
  });
  console.log((result.published ? 'Published release: ' : 'Rehearsal draft: ') + result.url);
  const { appendFile } = await import('node:fs/promises');
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'published=' + result.published + '\n');
  if (process.env.GITHUB_STEP_SUMMARY) await appendFile(process.env.GITHUB_STEP_SUMMARY,
    (result.published ? 'Published release: ' : 'Rehearsal draft: ') + result.url + '\n');
}
