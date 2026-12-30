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

ImageFlow runs on Macs with Apple silicon and macOS 13 or later. Download the `.dmg` of the latest release from [GitHub Releases](https://github.com/wirhabenzeit/imageflow/releases), open it and drag **ImageFlow** to **Applications**.

See [Getting started](https://imageflow.uk/guide/getting-started) for your first book and [updates](https://imageflow.uk/guide/getting-started#updates) for automatic updates and Stable/Beta channels. Open only books and templates you trust: templates run code.

## Develop

Use Node.js 22.20+ or 24.12+ on macOS.

```sh
npm ci
npm run dev
```

This opens a temporary copy of the Photobook starter with hot reloading. Edits to that copy are disposable. Use `npm run dev -- --last` to reopen your last book, or `npm run dev -- --starter calendar` for the Wall calendar starter.

```sh
npm run build          # build and type-check the app, templates and API examples
npm run test:unit      # unit tests
npm run test:unit -- layouts edit-bar   # only tests/layouts.test.ts and tests/edit-bar.test.ts
npm run test:pr        # before a pull request that touches Swift or desktop code: the Mac tests it needs, with the result on its commit
npm run test:desktop   # build, unit tests and hidden desktop suite
# only the smokes the branch's changes touch (after `npm run build && node scripts/stage-desktop.mjs`):
node scripts/run-smokes.mjs $(node scripts/smokes-for.mjs)
npm run package:mac    # package an ad-hoc-signed Mac app
```

A native AppKit app is in progress in [`mac/`](mac/README.md).

Desktop tests require Poppler (`brew install poppler`). See [Setup](docs/development/setup.md), [Testing and CI](docs/development/testing.md), and [Releasing](docs/releasing.md) for packaging, signing and release checks.

**Pull requests run no Mac tests on GitHub.** Before you open or update one that touches Swift or desktop code, push the branch and run `npm run test:pr` on a Mac. Without a green `local/…` status on its last commit such a pull request is not ready to merge ([the rule](docs/development/testing.md#before-a-pull-request-the-tests-on-a-mac)).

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
