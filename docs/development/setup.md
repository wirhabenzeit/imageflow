# Setup

You need a Mac with Xcode 26.6 or later, and Node.js 22.20+ or 24.12+. The app needs macOS 15 or later and no Node to run. Node is for the build and the tests: the pages that the app embeds are TypeScript and React.

```sh
npm ci
npm run start:mac    # checks the types, builds the app and opens it with a copy of the Photobook starter
```

[`mac/README.md`](../../mac/README.md) says how to open another book, how to work in Xcode, and how the app is tested, and [How the native app works](native/index.md) how it is built up. After a change in `src/` or `mac/web`, build the app again, which builds its pages too; `npm run build` checks their types.

The built-in sample books share their photographs. The files live once in `sample/shared/photos/`, and each sample's `photos.json` lists only the photos that book uses, with its own titles and captions. A plain `cp` of a sample folder leaves its `photos/` empty: copy those of `sample/shared/photos/` that it lists too, as the checks in `mac/checks` do. To add a photo, put the JPEG in `sample/shared/photos/` (about 6000 px on the long edge, quality 85) and list it in the `photos.json` of the samples that use it.

## The Electron app

ImageFlow 1.0 and 1.1 are an Electron app. All of it is on the branch `maintenance/1.1`, which releases it, and has its own [setup](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/development/setup.md), [tests](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/development/testing.md) and [signing](https://github.com/wirhabenzeit/imageflow/blob/maintenance/1.1/docs/signing.md) ([Two release lines](native-release.md#two-release-lines)). Comments here that name a file in `desktop/`, `portable/` or `scripts/smoke-*.mjs` mean the one on that branch.

## Icons and branding

The app, book and template icons have SVG sources in `resources/brand/`. The app also has a layered Icon Composer source, `ImageFlow.icon`, for macOS 26 Liquid Glass. Draw its layers as filled shapes, not strokes: macOS 26 closes an open stroked path for the glass edge and shows a line between its ends. After editing these sources, run `npm run build:icons` on a Mac with Xcode 26 or later. The catalogue is committed and not compiled by each build, since an older Xcode cannot read an Icon Composer icon. Commit the sources together with the generated `.icns` files, `resources/Assets.car` and DMG background in `resources/dmg/`.

The DMG window layout comes from `scripts/build-dmg-layout.py`. Outlined logo and wordmark SVGs live in `resources/brand/logo/`, in horizontal and stacked versions for light and dark backgrounds. They use Inter Display under the SIL Open Font License.

## Template API docs

Edit topics in `docs/template-api/` and examples in `docs/examples/`, then run:

```sh
npm run generate:docs
```

This updates the single-page reference and template skill. `tests/docs-topics.test.ts` checks that generated copies match their sources. See [Documentation site](docs-site.md) for navigation and site builds.
