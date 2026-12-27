import { run } from './verify-mac-signing.mjs';

/**
 * The SHA-1 hash of the one valid identity with this name, from what `security find-identity -v` prints. `codesign --sign` does not match names with letters such as "ö"
 * (docs/signing.md), so it gets the hash. One certificate that is in two keychains is listed twice, and is one.
 */
export function identityHash(output, name) {
  const wanted = name.trim().normalize('NFC');
  const found = new Set([...output.matchAll(/^\s*\d+\)\s+([0-9A-F]{40})\s+"(.*)"\s*$/gim)].filter(([, , other]) => other.normalize('NFC') === wanted).map(([, hash]) => hash.toUpperCase()));
  if (found.size === 1) return [...found][0];
  throw new Error(found.size ? found.size + ' certificates have the name in APPLE_SIGNING_IDENTITY. Remove the old ones, or name a keychain with only one of them in APPLE_SIGNING_KEYCHAIN.'
    : 'No valid identity has the name in APPLE_SIGNING_IDENTITY. `security find-identity -v -p codesigning` lists them; see docs/signing.md if the certificate is installed but not listed.');
}

export async function findIdentity(name, keychain) {
  const { stdout } = await run('security', ['find-identity', '-v', '-p', 'codesigning', ...(keychain ? [keychain] : [])]);
  return identityHash(stdout, name);
}
