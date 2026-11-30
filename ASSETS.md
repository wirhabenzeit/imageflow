# Brand assets, sample photographs and third-party files

The source code in this repository is released under the [MIT License](LICENSE). The files listed below are **not**
covered by it.

## ImageFlow name, logo and icons

Copyright © 2026 the ImageFlow authors. All rights reserved.

- `resources/brand/` (logo, wordmarks, icon sources and the Icon Composer icon)
- `resources/ImageFlow.icns`, `resources/ImageFlowBook.icns`, `resources/ImageFlowTemplate.icns`, `resources/Assets.car`
- `resources/extension-icon.png` (the app icon shown by the Claude Desktop extension)
- `resources/dmg/` (disk image background and window layout)

You may show them unmodified to refer to ImageFlow, for example in an article or a review, and they ship inside official
ImageFlow builds. A fork or other redistributed build must use its own name and icons and must not suggest that it is
an official ImageFlow release.

## Sample photographs

Copyright © 2026 the ImageFlow authors. All rights reserved.

- `sample/shared/photos/`, any `sample/*/photos/`, and each starter's `template/preview.jpg`
- the copies in `tests/compat/books/*/photos/`, `tests/compat/books/*/template/preview.jpg` and `tests/fixtures/*/photos/`
- the screenshots in `docs/images/`

New books don't receive the sample photographs. Release builds of the app don't contain the photographs themselves;
they contain pictures made from them: each starter's `template/preview.jpg`, which is part of the template and of every
book made from it, and the opening spreads shown in the template library. You may use the photographs to develop and
test ImageFlow and its templates, including books made with the development-build **Sample book (dev)** option. Other uses, such as publishing or selling the photographs on their own or in stock or image collections, need
permission.

## Sample route and texts

- `sample/starter/files/kvaenan.gpx` is a route recorded by an ImageFlow author. Copyright © 2026 the ImageFlow
  authors; the terms of the sample photographs apply to it.
- The sample texts and captions (`sample/*/texts/`, `sample/*/photos.json`, `sample/*/project.json`) were written for
  ImageFlow with a language model and are covered by the MIT License like the rest of the repository. So is the
  generated route `senja-road.gpx` kept in the compatibility snapshot (`tests/compat/books/starter/files/`) and in the
  test fixture `tests/fixtures/spread-starter/files/`.

## Third-party files

These keep their own licences, which are included next to them:

- Inter and Source Serif 4 fonts: SIL Open Font License 1.1 (`template/fonts/*-OFL.txt` in each starter)
- MapLibre GL JS and maplibre-contour: BSD-3-Clause (`template/vendor/LICENSES/` in the photobook starter). Both are
  published as bundles that already contain other packages, among them `@mapbox/point-geometry`, `@mapbox/tiny-sdf`,
  `@mapbox/vector-tile`, `@maplibre/geojson-vt`, `@maplibre/vt-pbf`, `gl-matrix`, `kdbush`, `pbf` and `potpack`, under
  MIT, ISC, BSD and similar licences. `template/vendor/LICENSES/` holds a licence file for each of them too, so a book
  made from the starter and a template exported from one carry the texts; the app's third-party notices list them as
  well. The list is `prebundled` in `scripts/generate-notices.mjs` and the texts are saved in
  `scripts/notices/starter-vendor.json`; `node scripts/generate-notices.mjs --starter-licences` writes the files from
  them, and a unit test (`tests/notices.test.ts`) fails when one is missing or differs.
- React and csstype type declarations: MIT. Their folder, `template/.imageflow-sdk/`, is not in the repository: the
  build writes it into each starter and the app writes it into every book it creates (`desktop/authoring-sdk.ts`),
  each package with its `LICENSE`.

## Third-party software in the app

Official builds contain third-party software: sharp with a prebuilt libvips, TypeScript, esbuild, React, pdf-lib and
the other packages bundled into the app's code. Every build writes the list, with each package's version, declared
licence, source and licence texts, to `THIRD-PARTY-NOTICES.txt` (`scripts/generate-notices.mjs`; the file is build
output and not in the repository). **Help → Acknowledgements** opens it; in a packaged app it is
`Contents/Resources/app.asar.unpacked/THIRD-PARTY-NOTICES.txt`.

Electron and Chromium bring their own notices, which packaging copies into the app as
`Contents/Resources/LICENSE.electron.txt` and `Contents/Resources/LICENSES.chromium.html`.
