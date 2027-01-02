<h1><picture>
  <source media="(prefers-color-scheme: dark)" srcset="resources/brand/logo/imageflow-horizontal-dark.svg">
  <img src="resources/brand/logo/imageflow-horizontal-light.svg" alt="ImageFlow" height="56">
</picture></h1>

**Designed in code. Composed by eye.**

ImageFlow is a macOS app for designing photobooks and wall calendars from photos, Markdown and editable templates. Arrange spreads, crop photos and edit text on the page, check the book as you work, and export PDFs.

[Documentation](https://imageflow.uk/) · [Getting started](https://imageflow.uk/guide/getting-started) · [Writing templates](https://imageflow.uk/templates/)

![Spreads of the Photobook starter in its light theme](docs/images/photobook-starter-light.jpg)

Sample artwork: [Photobook light](docs/images/photobook-starter-light.jpg) · [Photobook dark](docs/images/photobook-starter-dark.jpg) · [Calendar overview](docs/images/calendar-starter.jpg) · [January page](docs/images/calendar-month.png)

ImageFlow includes Photobook, Wall calendar and Typography templates. Each `.imageflow` book keeps its own layouts, settings and content, with support for linked files. Templates are TypeScript and React code; local AI agents can inspect, preview, check and edit books through MCP.

## Install

ImageFlow 1.2 runs on Macs with Apple silicon and macOS 15 or later. Download the `.dmg` of the latest release from [GitHub Releases](https://github.com/wirhabenzeit/imageflow/releases), open it and drag **ImageFlow** to **Applications**. On macOS 13 or 14, use [ImageFlow 1.1](https://github.com/wirhabenzeit/imageflow/releases/tag/v1.1.0), the last version for them.

See [Getting started](https://imageflow.uk/guide/getting-started) for your first book and [updates](https://imageflow.uk/guide/getting-started#updates) for automatic updates and Stable/Beta channels. Open only books and templates you trust: templates run code.

## Develop

You need a Mac with Xcode 26.6 or later, and Node.js 22.20+ or 24.12+. The app is written in Swift and needs no Node to run. Node is for the build and the tests: the pages of a book and the editor on them are TypeScript and React.

```sh
npm ci
npm run start:mac      # builds the app and opens it with a copy of the Photobook starter
```

Edits to that copy are disposable. After `npm ci` you can also build and run the app from `mac/ImageFlow.xcodeproj` in Xcode. [`mac/README.md`](mac/README.md) has the other ways to run the app and its tests.

```sh
npm run build          # the type checks of the TypeScript: the pages, the templates and the API examples
npm run test:unit      # the tests of the code in TypeScript
npm run test:unit -- layouts edit-bar   # only tests/layouts.test.ts and tests/edit-bar.test.ts
npm run test:pr        # before a pull request that touches Swift code: the Mac tests it needs, with the result on its commit
npm run test:mac       # all Swift tests and all checks of the app
```

The Swift code is in `mac/`, and the code that draws the pages of a book in `src/`. The pages are shown by embedded Chromium or, as an experiment in Settings, by WebKit. [How the native app works](docs/development/native/index.md) has the details. ImageFlow 1.0 and 1.1 were an Electron app, which has its own branch, [`maintenance/1.1`](https://github.com/wirhabenzeit/imageflow/tree/maintenance/1.1).

See [Setup](docs/development/setup.md), [Testing and CI](docs/development/testing.md), and [Releasing](docs/releasing.md) for packaging, signing and release checks.

**Pull requests run no Mac tests on GitHub.** Before you open or update one that touches Swift code, push the branch and run `npm run test:pr` on a Mac. Without a green `local/swift` status on its last commit such a pull request is not ready to merge ([the rule](docs/development/testing.md#before-a-pull-request-the-tests-on-a-mac)).

## Documentation

The [documentation site](https://imageflow.uk/) is built from [`docs/`](docs):

- [User guide](docs/guide/getting-started.md): books, assets, editing, the workspace and PDF export.
- [Template authoring](docs/templates/index.md): layouts, parameters, editors and the template API.
- [Agent connection and tools](docs/mcp.md): local MCP setup, book commands, checks and previews.
- [Development](docs/development/setup.md): setup, tests, branding and releases.
- [Documentation maintenance](docs/development/docs-site.md): sources, generation, link checks and publishing.

Edit template API topics in `docs/template-api/`, then run `npm run generate:docs` to update the combined reference and [agent skill](skills/imageflow-templates/SKILL.md). Design proposals and early implementation plans are kept as history in the site's Development section.

## License

The source code is released under the [MIT License](LICENSE). The ImageFlow name, logo and icons and the sample photographs are not covered by it; see [ASSETS.md](ASSETS.md) for what applies to them.
