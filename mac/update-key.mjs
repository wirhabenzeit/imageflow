// The EdDSA key that updates of the app are signed with, besides the Developer ID signature: Sparkle installs nothing without it (mac/Sources/App/SparkleUpdater.swift).
// The public half is in the app, as SUPublicEDKey. The private half is the owner's: Sparkle's generate_keys makes it, and the release job gets it as SPARKLE_ED_PRIVATE_KEY
// (docs/development/native-release.md, The key of the updates).
import { createPrivateKey, createPublicKey, randomBytes, sign, verify } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const placeholder = 'THE-OWNER-SETS-THIS';
/** What Sparkle's generate_keys printed for the owner's key. A change of it cuts off every app that has the old one. */
export const releasePublicKey = 'HK6U3Qw6GfarhoirDGw8Uek/tNUKkrzy7xtg3xJO4bI=';
/** Of development builds, which look for no updates. Nobody has its private half. */
const developmentPublicKey = '5igokYqseB/y2fUAWVrr3ptsOCU02Nz73jzXVt4bJuw=';

const base64 = (value, name) => {
  const clean = (value ?? '').trim(), bytes = Buffer.from(clean, 'base64');
  if (!bytes.length || bytes.toString('base64') !== clean) throw new Error(name + ' is not base64.');
  return bytes;
};
const publicObject = (key) => {
  const bytes = base64(key, 'The public key of the updates');
  if (bytes.length !== 32) throw new Error('The public key of the updates has ' + bytes.length + ' bytes, not 32.');
  return createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: bytes.toString('base64url') }, format: 'jwk' });
};
/** The public half of a key, as SUPublicEDKey. */
export const publicKeyOf = (key) => Buffer.from(createPublicKey(key).export({ format: 'jwk' }).x, 'base64url').toString('base64');

/**
 * SUPublicEDKey of a build. SPARKLE_ED_PUBLIC_KEY takes its place for a rehearsal with a throwaway key; mac/sign.mjs gives such an app no Developer ID.
 * `own`: the committed key of releases.
 */
export function updatePublicKey(configuration, env = process.env, own = releasePublicKey) {
  const key = env.SPARKLE_ED_PUBLIC_KEY?.trim() || (configuration === 'release' ? own : developmentPublicKey);
  if (key === placeholder) {
    throw new Error('The public key of the updates is not set, so no release can be built. Put what Sparkle\'s generate_keys prints into releasePublicKey in mac/update-key.mjs ' +
      '(docs/development/native-release.md, The key of the updates). To try a release build, give a throwaway key in SPARKLE_ED_PUBLIC_KEY: node mac/update-key.mjs throwaway');
  }
  publicObject(key);
  return key;
}
/** Takes the private key out of the environment, which every program that is started from here inherits. For `updatePrivateKey` and `signUpdate`. */
export function takePrivateKey(env = process.env) {
  const { SPARKLE_ED_PRIVATE_KEY } = env;
  delete env.SPARKLE_ED_PRIVATE_KEY;
  return { SPARKLE_ED_PRIVATE_KEY };
}
/** The key in SPARKLE_ED_PRIVATE_KEY: what `generate_keys -x` writes, base64 of the 32 bytes of the seed. */
export function updatePrivateKey(env = process.env) {
  if (!env.SPARKLE_ED_PRIVATE_KEY?.trim()) throw new Error('SPARKLE_ED_PRIVATE_KEY is required: without its signature, no app installs the update (docs/development/native-release.md, The key of the updates).');
  const seed = base64(env.SPARKLE_ED_PRIVATE_KEY, 'SPARKLE_ED_PRIVATE_KEY');
  if (seed.length !== 32) throw new Error('SPARKLE_ED_PRIVATE_KEY has ' + seed.length + ' bytes, not the 32 that generate_keys -x writes.');
  // PKCS #8 of an Ed25519 key is this and the seed.
  return createPrivateKey({ key: Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), seed]), format: 'der', type: 'pkcs8' });
}
export const verifyUpdate = (bytes, signature, key) => verify(null, bytes, publicObject(key), base64(signature, 'The signature of the update'));
/** The signature of an archive, as Sparkle's sign_update makes it. `key`: SUPublicEDKey of the app in it, which has to belong to the private key. */
export function signUpdate(bytes, key, env = process.env) {
  const secret = updatePrivateKey(env);
  if (publicKeyOf(secret) !== key) throw new Error('SPARKLE_ED_PRIVATE_KEY does not belong to the public key in the app. Installed apps would refuse the update.');
  const signature = sign(null, bytes, secret).toString('base64');
  if (!verifyUpdate(bytes, signature, key)) throw new Error('The signature of the update could not be verified.');
  return signature;
}
/** Throws unless SPARKLE_ED_PRIVATE_KEY is the private half of the key that releases have, so that a release job stops before it builds. */
export function checkPrivateKey(env = process.env, own = releasePublicKey) {
  if (publicKeyOf(updatePrivateKey(env)) !== updatePublicKey('release', {}, own)) throw new Error('SPARKLE_ED_PRIVATE_KEY does not belong to releasePublicKey in mac/update-key.mjs. Installed apps would refuse the update.');
}
/** For tests and rehearsals. */
export function throwawayKey() {
  const seed = randomBytes(32).toString('base64');
  return { privateKey: seed, publicKey: publicKeyOf(updatePrivateKey({ SPARKLE_ED_PRIVATE_KEY: seed })) };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [mode, configuration] = process.argv.slice(2);
  // For mac/build.sh, which stops before it builds.
  if (mode === 'check') {
    try { updatePublicKey(configuration); } catch (error) { console.error(error.message); process.exit(1); }
  } else if (mode === 'check-private') {
    checkPrivateKey();
    console.log('SPARKLE_ED_PRIVATE_KEY belongs to the public key of releases.');
  } else if (mode === 'throwaway') {
    const { privateKey, publicKey } = throwawayKey();
    console.log('export SPARKLE_ED_PUBLIC_KEY=' + publicKey + '\nexport SPARKLE_ED_PRIVATE_KEY=' + privateKey);
  } else throw new Error('Usage: node mac/update-key.mjs check development|release, check-private, or throwaway');
}
