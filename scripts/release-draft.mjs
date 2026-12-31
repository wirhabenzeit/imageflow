import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { basename } from 'node:path';
import { pathToFileURL } from 'node:url';
import { run } from './verify-mac-signing.mjs';
import { releaseMetadata } from './release-metadata.mjs';
import { appOfTag, compareVersions, releaseAssets } from './release-app.mjs';

/** Throws unless the files are those of the app that this version is, no more and no less. */
export function requireReleaseFiles(version, files) {
  assert.deepEqual(files.map((file) => basename(file)).sort(), releaseAssets(version).sort(), 'These are not the files of ImageFlow ' + version + '.');
}

export async function findRelease(tag, request) {
  const published = await request('/releases/tags/' + encodeURIComponent(tag));
  if (published.status === 200) {
    assert.ok(published.body?.tag_name === tag && typeof published.body.draft === 'boolean', 'Invalid release-lookup response.');
    return published.body;
  }
  if (published.status !== 404) throw new Error('Release lookup failed with HTTP ' + published.status + '. No release was created.');
  // The tag endpoint excludes pending drafts. Confirm their absence with a complete,
  // authenticated listing; an error on any page must stop creation as well.
  const matches = [];
  for (let page = 1; ; page++) {
    const response = await request('/releases?per_page=100&page=' + page);
    if (response.status !== 200) throw new Error('Draft lookup failed with HTTP ' + response.status + '. No release was created.');
    assert.ok(Array.isArray(response.body), 'Invalid release-list response.');
    matches.push(...response.body.filter((release) => release.tag_name === tag));
    if (matches.length > 1) throw new Error('Multiple releases already use ' + tag + '. Inspect the drafts before retrying.');
    if (response.body.length < 100) return matches[0];
  }
}

/**
 * The published release of the same app that comes just before `tag`, from which the generated notes start. Left to itself GitHub starts from a release of its own choice,
 * which with two release lines may be one of the other branch: the notes of 1.1.1 would then list what went into the native app. They are what the updater shows.
 * Undefined for the first release of an app, where GitHub chooses.
 */
export async function previousTag(tag, request) {
  const app = appOfTag(tag), earlier = [];
  for (let page = 1; ; page++) {
    const response = await request('/releases?per_page=100&page=' + page);
    if (response.status !== 200) throw new Error('Release listing failed with HTTP ' + response.status + '. No release was created.');
    assert.ok(Array.isArray(response.body), 'Invalid release-list response.');
    earlier.push(...response.body.filter((release) => release.draft === false && appOfTag(release.tag_name) === app && compareVersions(release.tag_name.slice(1), tag.slice(1)) < 0).map((release) => release.tag_name));
    if (response.body.length < 100) break;
  }
  return earlier.sort((a, b) => compareVersions(b.slice(1), a.slice(1)))[0];
}

/** What is written by hand for the people who update, above the list of pull requests that GitHub makes: that list alone is what the updater shows otherwise. */
export const notesFile = (tag) => 'docs/release-notes/' + tag.slice(1) + '.md';

export async function publishDraft({ tag, prerelease, files, notes }, request, execute = run) {
  const existing = await findRelease(tag, request);
  if (existing) {
    assert.equal(existing.draft, true, 'Refusing to modify a published release.');
    await execute('gh', ['release', 'upload', tag, ...files, '--clobber']);
  } else {
    const previous = await previousTag(tag, request);
    await execute('gh', ['release', 'create', tag, ...files, '--draft', '--verify-tag', ...(notes ? ['--notes-file', notes] : []), '--generate-notes', ...(previous ? ['--notes-start-tag', previous] : []), '--title', 'ImageFlow ' + tag, ...(prerelease ? ['--prerelease'] : [])]);
  }
  const { stdout } = await execute('gh', ['release', 'view', tag, '--json', 'isDraft,url,assets']);
  const release = JSON.parse(stdout);
  assert.equal(release.isDraft, true, 'The release must remain a draft.');
  for (const file of files) assert.ok(release.assets.some((asset) => asset.name === basename(file)), 'Missing release asset: ' + basename(file));
  return release.url;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const info = releaseMetadata({ refType: 'tag', tag: process.env.RELEASE_TAG, version: process.env.RELEASE_VERSION });
  const files = process.argv.slice(2);
  requireReleaseFiles(info.version, files);
  const repo = process.env.GH_REPO;
  assert.match(repo ?? '', /^[\w.-]+\/[\w.-]+$/, 'GH_REPO must identify the release repository.');
  assert.ok(process.env.GH_TOKEN, 'GH_TOKEN is required for authenticated draft lookup.');
  const base = process.env.GITHUB_API_URL || 'https://api.github.com';
  const notes = notesFile(info.tag);
  const url = await publishDraft({ ...info, files, notes: existsSync(notes) ? notes : undefined }, async (path) => {
    const response = await fetch(base + '/repos/' + repo + path, {
      headers: { Accept: 'application/vnd.github+json', Authorization: 'Bearer ' + process.env.GH_TOKEN }, redirect: 'error',
    });
    return { status: response.status, body: response.status === 200 ? await response.json() : undefined };
  });
  console.log('Draft release: ' + url);
  if (process.env.GITHUB_STEP_SUMMARY) {
    const { appendFile } = await import('node:fs/promises');
    await appendFile(process.env.GITHUB_STEP_SUMMARY, 'Draft release: ' + url + '\n');
  }
}
