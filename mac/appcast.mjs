// The appcasts of the native app: what installed apps read to find a later release, one file for each channel (docs/development/native-release.md, Updates).
//
// The app takes only a file that the key of the updates has signed (SURequireSignedFeed in mac/Info.plist). That key is in the release job alone, and the website is published without
// it. So each release brings both files with it, signed (mac/sign-update.mjs), and scripts/generate-update-feeds.mjs publishes those of the newest release as they are, byte for byte.
//
// Imports only Node and mac/update-key.mjs, as it runs in the process that has the key (tests/sign-update.test.ts).
import { signUpdate, verifyUpdate } from './update-key.mjs';

export const channels = ['stable', 'beta'];
/** The channel that a version is in by itself; undefined for one that is never published. Swift: `UpdateChannel(ofVersion:)`. */
export const channelOf = (version) => { const [, pre] = /^\d+\.\d+\.\d+(?:-(beta)\.\d+)?$/.exec(version) ?? [null, null]; return pre === null ? undefined : pre ?? 'stable'; };
/** The files of a release by channel. Sparkle's sign_update takes a file for an appcast by `.xml`. */
export const appcastAsset = (version, channel) => `ImageFlow-${version}-appcast-${channel}.xml`;

const escapeXML = (text) => String(text).replace(/[&<>"']/g, (letter) => `&#${letter.charCodeAt(0)};`);
/**
 * The appcast of `channel` as it is while `release` is the newest: with that release, or with none if it is a beta and the channel is stable. That empty one is what the stable channel
 * has until there is a final release, so that an app that asks is told that it is up to date. A rehearsal (`-test.N`) is in no channel, so both of its files are empty.
 *
 * `release`: what `describeUpdate` of mac/sign-update.mjs says, and `url` of the ZIP. `bundleID`: of the app in it; the app refuses an appcast of another one (SURequireFeedBundleIdentifier).
 * A beta says that it is one (`sparkle:channel`), also in the beta file: the app allows it only in its beta channel, whatever file it stands in.
 */
export function appcast(channel, release, { bundleID, date = new Date() }) {
  if (!channels.includes(channel)) throw new Error('No channel: ' + channel);
  const own = channelOf(release.version), isIn = own === 'stable' || own === channel;
  // `legacyImport`: whether this release still takes over what the Electron app left. An app whose own import failed takes only such a release (mac/Sources/Updates/AppUpdater.swift).
  const item = !isIn ? '' : `    <item>
      <title>${escapeXML(release.version)}</title>
      <pubDate>${date.toUTCString()}</pubDate>
${own === 'beta' ? '      <sparkle:channel>beta</sparkle:channel>\n' : ''}      <sparkle:version>${escapeXML(release.build)}</sparkle:version>
      <sparkle:shortVersionString>${escapeXML(release.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${escapeXML(release.minimumSystemVersion)}</sparkle:minimumSystemVersion>
      <imageflow:legacyImport>${release.legacyImport === true}</imageflow:legacyImport>
      <enclosure url="${escapeXML(release.url)}" length="${release.size}" type="application/octet-stream" sparkle:edSignature="${escapeXML(release.edSignature)}" />
    </item>
`;
  return `<?xml version="1.0" encoding="utf-8"?>
<!-- Signed at the end: a change to this file makes every installed app refuse it. -->
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:imageflow="https://imageflow.uk/updates">
  <channel>
    <title>ImageFlow</title>
    <sparkle:bundleIdentifier>${escapeXML(bundleID)}</sparkle:bundleIdentifier>
${item}  </channel>
</rss>
`;
}

// As Sparkle 2.11.1 has it: `signAppcast` in common_cli/Signing.swift writes it, `SPUExtractAppcastContent` reads it. The signature is of all bytes before this comment.
const begin = '<!-- sparkle-signatures:\n';
/** The same as `sign_update FILE.xml` without its warning in the file, by the same key as the ZIP. mac/checks/upgrade.mjs has Sparkle read the result, and its tool verify it. */
export function signAppcast(text, publicKey, env) {
  if (text.includes(begin)) throw new Error('This appcast is signed already.');
  const bytes = Buffer.from(text, 'utf8');
  return text + begin + 'edSignature: ' + signUpdate(bytes, publicKey, env) + '\nlength: ' + bytes.length + '\n-->\n';
}
/** What was signed, or an error. `bytes`: the file. */
export function verifiedAppcast(bytes, publicKey) {
  const at = bytes.lastIndexOf(begin), [, signature, length] = at < 0 ? [] : /^edSignature: (\S+)\nlength: (\d+)\n-->\n$/.exec(bytes.subarray(at + begin.length).toString('utf8')) ?? [];
  if (!signature) throw new Error('This appcast is not signed.');
  const signed = bytes.subarray(0, at);
  if (signed.length !== Number(length) || !verifyUpdate(signed, signature, publicKey)) throw new Error('The signature of this appcast is not that of the key in the app.');
  return signed.toString('utf8');
}
