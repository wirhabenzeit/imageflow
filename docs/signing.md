# Mac signing and notarization

This page has the credentials and where they are kept. How the app is built, signed, notarized and packaged is in [Releasing the native Mac app](development/native-release.md), with [the steps on your own Mac](development/native-release.md#steps-for-the-owner). The Electron app uses the same credentials, on the branch that releases it ([its copy of this page](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/signing.md)).

Use a Mac with Apple silicon. Xcode provides `codesign`, `notarytool`, `stapler`, `ditto` and `hdiutil`.

## Local credentials

Create a **Developer ID Application** certificate through the Apple Developer account or Xcode, and install it in the login keychain with its matching private key. `security find-identity -v -p codesigning` lists the usable identities. An Apple Development or Apple Distribution identity is not sufficient for direct distribution.

A certificate copied from another Mac, such as from a `.p12` export, may show as "not trusted" and `security find-identity -v -p codesigning` lists no valid identity. A `.p12` carries the certificate and key but not the intermediate certificate that issued it, which is missing from this Mac's keychain. Install it from [apple.com/certificateauthority](https://www.apple.com/certificateauthority/): **Developer ID - G2** for a Developer ID Application certificate, or **Worldwide Developer Relations - G3** for Apple Development and Apple Distribution. Each certificate names its issuer in its *Authority Information Access* field. Passing the identity's SHA-1 hash from `security find-identity` as `codesign --sign` also works when the name has characters such as "ö" that `codesign` does not match.

For local releases with saved notarytool credentials, set `APPLE_NOTARY_PROFILE` to the profile name and `APPLE_SIGNING_IDENTITY` to the installed Developer ID Application identity.

For API key authentication, create an App Store Connect **team API key** with notarization access. Keep its downloaded `.p8` file, Key ID and Issuer ID together. A release build reads:

| Environment variable | Value |
| --- | --- |
| `APPLE_SIGNING_IDENTITY` | Full `Developer ID Application: … (TEAMID)` identity name |
| `APPLE_SIGNING_KEYCHAIN` | Optional path to a dedicated signing keychain |
| `APPLE_PROVISIONING_PROFILE` | Optional path to the Developer ID provisioning profile; see [iCloud](#icloud) |
| `APPLE_API_KEY` | Path to the downloaded `.p8` file |
| `APPLE_API_KEY_ID` | API Key ID |
| `APPLE_API_ISSUER` | Team API key's Issuer ID |

Set these in the environment before running `node mac/sign.mjs` and `node mac/release.mjs`. Signing alone does not submit anything to Apple; `mac/release.mjs` notarizes.

## GitHub Actions credentials

In Keychain Access, export only the Developer ID Application identity, including its private key, as a password-protected `.p12`. Store the following **environment secrets** under **Settings → Environments → release**:

| Secret | Contents |
| --- | --- |
| `APPLE_CERTIFICATE_P12_BASE64` | Base64-encoded `.p12` identity |
| `APPLE_CERTIFICATE_PASSWORD` | Password protecting that `.p12` |
| `APPLE_SIGNING_IDENTITY` | Full Developer ID Application identity name |
| `APPLE_API_KEY_BASE64` | Base64-encoded `.p8` file |
| `APPLE_API_KEY_ID` | API Key ID |
| `APPLE_API_ISSUER` | Issuer ID |
| `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded Developer ID provisioning profile; see [iCloud](#icloud) |

A release from `main` also needs `SPARKLE_ED_PRIVATE_KEY` there ([The key of the updates](development/native-release.md#the-key-of-the-updates)).

Configure `release` to allow only **tags matching `v*`**, require approval from `wirhabenzeit`, and disable administrator bypass. Self-review is allowed so the sole maintainer can approve their own release tags; an explicit approval is still required. Remove all repository-level copies of these secrets. Adding `environment: release` to YAML does not configure those GitHub protection settings by itself.

The [release workflow](../.github/workflows/release.yml) checks that the tagged commit belongs to `origin/main` (`scripts/release-branch.mjs`) before the protected job is scheduled, then checks it again after approval. The reviewer should inspect the tagged commit and workflow before approving credential access.

Credential access is limited to individual steps of one job, which builds nothing and installs no npm packages ([The workflow](development/native-release.md#the-workflow)):

1. `release-secrets.mjs` validates the six signing and notarization secrets, decoding and parsing the API key in memory. An empty or invalid key fails here without writing it to disk.
2. `mac/credentials.mjs sign` first requires the seventh secret, the provisioning profile, when the tag will be published (a final version or a `-beta.N`), and stops without it. It then imports the certificate into a temporary keychain, signs the app that another job built, restores the original search list, and deletes the keychain. The intermediate `.p12` is removed immediately after import. This step never writes an API key file.
3. `mac/credentials.mjs notarize` creates a fresh temporary keychain for DMG signing and writes the API key only for this operation. Its cleanup restores and verifies the original search list and removes the keychain and key file, including when the operation fails.

The helper passes neither the encoded certificate/key secrets nor the certificate password to the signing/notarization child process. Cleanup failures fail the job while still attempting to remove every temporary credential file. The release environment's human approval is the credential-access boundary.

## iCloud

The iCloud sync backend (#292) uses CloudKit, which needs entitlements that a Developer ID app may only claim with a **provisioning profile** embedded in its bundle. The App ID `ch.wirhabenzeit.imageflow` (team `DX96FWY9AX`) has iCloud with CloudKit and the container `iCloud.ch.wirhabenzeit.imageflow`, and Push Notifications; its **Developer ID** profile (Certificates, Identifiers & Profiles → Profiles, type *Developer ID*) covers both, in the Production environment.

- With `APPLE_PROVISIONING_PROFILE` and a Developer ID identity, signing embeds the profile, and the main app alone gets `mac/entitlements/app.icloud.plist`: `application-identifier`, `team-identifier`, `icloud-container-identifiers`, `icloud-services: CloudKit`, `icloud-container-environment: Production` and `aps-environment: production`. `mac/sign.mjs` has the full list of what each file in `mac/entitlements` may say (`expectedEntitlements`) and neither signs nor accepts an app when one differs. An app with a Developer ID also has to be ImageFlow of that team, with helpers and an extension of its own.
- Without a profile, nothing claims iCloud and no profile is embedded. Such builds report iCloud as unavailable in Settings → Sync.
- In the release workflow, `mac/credentials.mjs sign` writes `APPLE_PROVISIONING_PROFILE_BASE64` to a temporary file for the signing step only. A tag that will be published (a final version or a `-beta.N`) is not signed without that secret: the step fails. Only a rehearsal tag (`-test.N`), which stays a draft, is built without iCloud when the secret is missing.

**A Developer ID app that claims iCloud without a matching embedded profile is killed at launch** ("Launchd job spawn failed"), and a Mac with the profile *installed* (double-clicked, System Settings → General → Device Management) hides that, because macOS then uses the installed copy. So whenever the main app claims iCloud, `mac/sign.mjs` checks the profile inside the bundle: present, for this App ID and team, a Developer ID profile (every Mac), Production, covering the container and push, and not expired. Do not install the profile on the Macs that test releases.

The check also requires the profile to name the certificate the app is signed with: a renewed Developer ID certificate needs a new profile. A build signed with a profile must claim iCloud, and one that embeds a profile without claiming iCloud fails too, so a release never ships without iCloud by accident.

A new App ID–container link takes minutes to reach CloudKit; until then, saves fail with `permissionFailure` "Invalid bundle ID for container". The CloudKit schema (record type `Blob` with `data`, `asset`, `size`, `sha256`) must be deployed to Production in the CloudKit Console.

## Verification

Release builds fail if signing, notarization, stapling or Gatekeeper assessment fails. To inspect a built app manually:

```sh
codesign --verify --deep --strict --verbose=2 .build/mac-release/ImageFlow.app
codesign --display --verbose=4 .build/mac-release/ImageFlow.app
spctl --assess --verbose=4 --type execute .build/mac-release/ImageFlow.app
xcrun stapler validate .build/mac-release/ImageFlow.app
xcrun stapler validate out/ImageFlow-<version>-native-arm64.dmg
spctl --assess --verbose=4 --type open --context context:primary-signature out/ImageFlow-<version>-native-arm64.dmg
```

Gatekeeper should report `accepted` and `source=Notarized Developer ID`. The entitlements of each program are in [Signing](development/native-release.md#signing); `codesign --display --entitlements :- …/ImageFlow.app` prints them, and `security cms -D -i …/ImageFlow.app/Contents/embedded.provisionprofile` the profile.

References: [Apple's Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/), [Apple's notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), [GitHub's temporary signing keychain setup](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications).
