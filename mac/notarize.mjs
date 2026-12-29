// Has Apple notarize an app or a disk image, and staples the ticket to it, with the tools of Xcode alone. Imports no npm package: the release job runs this beside its
// credentials, without node_modules (docs/development/native-release.md, The workflow).
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { run } from '../scripts/verify-mac-signing.mjs';

/** The credentials that `macBuildOptions` found (scripts/mac-build-options.mjs), for notarytool. */
export const notaryArguments = ({ keychainProfile, appleApiKey, appleApiKeyId, appleApiIssuer }) => keychainProfile ? ['--keychain-profile', keychainProfile]
  : ['--key', appleApiKey, '--key-id', appleApiKeyId, '--issuer', appleApiIssuer];

/** Throws, with what Apple says is wrong, unless it accepts `appPath`. In the shape of @electron/notarize, for `notarizeMacRelease`. `execute` and `pause`: tests have others. */
export async function notarize({ appPath, ...credentials }, execute = run, pause = sleep) {
  const own = notaryArguments(credentials), work = await mkdtemp(join(tmpdir(), 'imageflow-notarize-'));
  // Never the message of the error: it has the whole command, and with it the credentials.
  const xcrun = (...args) => execute('xcrun', args).then(({ stdout, stderr }) => ({ ok: true, stdout, stderr }), ({ stdout = '', stderr = '', code }) => ({ ok: false, stdout, stderr: stderr || 'It ended with ' + code }));
  try {
    let archive = appPath;
    if (!/\.(dmg|pkg|zip)$/.test(appPath)) {
      archive = join(work, 'submission.zip');
      await execute('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', appPath, archive]);
    }
    const sent = await xcrun('notarytool', 'submit', archive, ...own, '--wait', '--output-format', 'json');
    let answer;
    try { answer = JSON.parse(sent.stdout); } catch { throw new Error('notarytool gave no answer for ' + appPath + ':\n' + sent.stdout + sent.stderr); }
    if (!sent.ok || answer.status !== 'Accepted') {
      const log = answer.id ? await xcrun('notarytool', 'log', answer.id, ...own) : undefined;
      throw new Error('Apple did not notarize ' + appPath + ': ' + (answer.status ?? answer.message ?? 'no status') + '\n' + sent.stderr + (log ? log.stdout || log.stderr : ''));
    }
    console.log('Accepted by Apple: ' + appPath + ' (' + answer.id + ')');
  } finally { await rm(work, { recursive: true, force: true }); }
  // The ticket can take a moment to reach the server that stapler asks.
  for (let attempt = 1; ; attempt++) {
    const stapled = await xcrun('stapler', 'staple', appPath);
    if (stapled.ok) return;
    if (attempt === 5) throw new Error('The ticket could not be stapled to ' + appPath + ':\n' + stapled.stdout + stapled.stderr);
    await pause(attempt * 5000);
  }
}
