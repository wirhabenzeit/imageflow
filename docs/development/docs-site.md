# Documentation site

[VitePress](https://vitepress.dev) builds the site from `docs/`. Configuration, theme and separate dependencies live in `site/`.

```sh
cd site
npm ci
npm run dev       # preview at http://localhost:5173/
npm run build     # build and check links
```

Output is written to `site/.vitepress/dist/`.

## Content and navigation

| Section | Sources |
| --- | --- |
| Guide | `docs/guide/` |
| Templates | `docs/templates/`, `docs/mcp.md`, `docs/template-api/` |
| Development | `docs/development/`, `docs/releasing.md`, `docs/signing.md`, `docs/decisions/` |
| History | Plans, proposals and dated measurements marked with a historical banner |

The template API sidebar and topic table use `docs/template-api/topics.json`. Topic files are shared with the MCP server and template skill. The generated single-page `docs/template-api.md` is excluded.

Keep the README focused on an introduction, installation, development commands and links into the site. Maintain detailed user instructions in `docs/guide/` and developer instructions in `docs/development/`.

Keep Markdown links relative for GitHub. The site redirects single-page API links to matching topics and links outside `docs/` to GitHub.

Add pages to the sidebar in `site/.vitepress/config.mts`. Every Markdown file below `docs/` is built and searchable unless `srcExclude` in that file names it, whether or not a sidebar lists it, so a page that belongs in no sidebar does not belong in `docs/`.

### Historical pages and working notes

A plan that has been carried out, a superseded proposal or a dated measurement becomes a historical page in three steps:

1. Add its path below `docs/`, without `.md`, to the `history` list in `site/.vitepress/config.mts`. The site then shows the historical banner on it.
2. Move its sidebar entry to the **History** group.
3. Make the first line under its title say so for readers on GitHub: `> **Historical document, not maintained.**`, followed by what superseded it and where the current description is. Set its `Status:` line to `historical` if it has one. Leave the rest as it was written.

Decision records in `docs/decisions/` are not historical pages. Their text records the decision as it was made: a later change is a dated *Since then* note under the paragraph it concerns, and a later record that changes an earlier one is named under the earlier one's status (*Amended by*, *Superseded in part by*). The status line starts with `proposed`, `accepted` (decided, and for a decision that is a rule rather than a feature, in force) or `implemented`, or `accepted; phases 1–2 implemented` for a record built in part, followed by the date of the decision.

Working notes do not go into `docs/`: follow-ups to a test session, review findings, anything that names a person's book or files. They go into `notes/` at the top of the repository, which is neither built into the site nor staged into the app (`scripts/stage-desktop.mjs` copies only `docs/template-api/` and `docs/examples/`). Raw measurements stay in `docs/benchmarks/` and `docs/performance/`, which the site excludes; a site page that links to them links to GitHub. Experiments are in `spikes/`, with the code that replaced each listed in its [README](../../spikes/README.md).

## Branding

The tagline is **Designed in code. Composed by eye.** Use it consistently in the app's About and start windows, the README, and the documentation site's home page and description.

The navigation uses the light/dark ImageFlow wordmarks from `resources/brand/logo/`; the home page and favicon use the app mark from the same folder. VitePress serves these canonical SVGs as its public assets, so logo changes require no copy or separate regeneration. The header follows the site's theme switch, and asset URLs respect `DOCS_BASE`.

## Checks and publishing

The shared **Pages** workflow (`.github/workflows/pages.yml`) builds every pull request and push to `main`. VitePress rejects missing page links; `site/scripts/check-links.mjs` checks internal links and anchors in the built page content. Pull requests never deploy.

On pushes to `main`, published-release changes and manual runs from `main`, the workflow publishes to two addresses:

- **[imageflow.uk](https://imageflow.uk)** (Cloudflare Pages project `imageflow`): `site/.vitepress/dist/` with the stable/beta update feeds generated under `updates/`. ImageFlow 1.0.0 and later read their feeds here.
- **[wirhabenzeit.github.io/imageflow](https://wirhabenzeit.github.io/imageflow/)** (GitHub Pages): the same `updates/` folder, for builds before 1.0.0, which read their feeds here and refuse redirects. Every documentation page there is a stub that forwards to the same page on imageflow.uk (`scripts/pages-redirects.mjs`). Never give this GitHub Pages site a custom domain: GitHub would then redirect the feeds too.

imageflow.uk deploys first and GitHub Pages only after it succeeds, so the old address never forwards to a site that is not there. Release-triggered builds check out current `main`, so refreshing feeds also retains the current documentation. A failed docs build, link check or feed/API request stops deployment and leaves both sites intact. The verify job checks the live feeds at both addresses.

Keep the shared workflow as the only deployment workflow for either address: a separate docs-only or feeds-only deployment would replace the other component. Production runs share one concurrency group across all triggers.

Set **Settings → Pages → Build and deployment → Source** to **GitHub Actions**. Keep the `github-pages` environment open to `main` and `v*` tags, because release events run in the release tag's context. The Cloudflare deployment needs the repository secret `CLOUDFLARE_API_TOKEN` (an account API token with *Cloudflare Pages: Edit*) and the repository variable `CLOUDFLARE_ACCOUNT_ID`. The site is built for the root path; `DOCS_BASE` sets another base path for previews.

## Template screenshots

The README and guide use committed artwork in `docs/images/`. Regenerate it after changing a built-in sample or template:

```sh
brew install poppler  # PDF rasterization, once on macOS
npm run screenshots:templates
```

The command builds and stages the desktop app, then `scripts/generate-template-screenshots.mjs` opens disposable copies of the current `sample/starter` and `sample/calendar` books with an isolated app profile. It runs the real Book check, exports print PDFs, crops each page to its TrimBox, rasterizes them with Poppler, and composes light/dark photobook sheets, a calendar sheet (cover and all twelve months), and a detailed January page. It fails on render errors before replacing the images. The photobook sheets show the saved sample spreads, without appended examples of unused layouts. Sample files and personal books are not modified.

For a review output folder, use `npm run screenshots:templates -- --output .build/template-screenshots`. Commit the refreshed images with the template changes; the Pages build copies these images rather than regenerating them.

These are separate from `preview.jpg` inside each template (the authored New Book tile) and the hash-named opening-spread thumbnails generated by `scripts/render-template-previews.mjs` during Mac packaging. That packaging step does not refresh documentation images.

### Refresh PRs

The **Template screenshots** workflow regenerates the four images from the current `main` and opens a pull request with them. It is started by hand, after a stable release or whenever a built-in sample or template has changed:

```sh
gh workflow run template-screenshots.yml --ref main
```

or **Actions → Template screenshots → Run workflow → main**. Dispatches from other branches are skipped, and ordinary commits do not trigger it.

The workflow also lists a `release: published` trigger for non-prerelease releases, but the Release workflow never sets it off: it publishes with the workflow's own `GITHUB_TOKEN`, and GitHub starts no release-event workflow for that (the reason Release starts Pages with an explicit `workflow_dispatch`, see [Releasing](../releasing.md#stable-and-beta-updates)). Only a release published by hand in the browser would start it. The manual run is therefore a step of the [release checklist](../releasing.md#published-downloads).

The macOS job renders with read-only repository access, then validates the documentation with the new images. Only after it succeeds does a separate Ubuntu job receive permission to update `automation/template-screenshots` and open or update one image-only PR. No diff means no new PR; an existing refresh PR that becomes unnecessary is closed. The action is pinned to a release commit. Do not put hand edits on this managed branch.

The publisher checks that the rendered source belongs to current main and its rendering inputs are unchanged. A docs-only main advance is allowed; newer app/sample inputs skip the older artifact, so run the workflow again from `main` to refresh them. Rendering, PDF checks or docs/link failures never publish images. The bot does not merge its PR: review the artwork, run its checks, then merge to publish through Pages.

One repository setup step is required: **Settings → Actions → General → Workflow permissions → Allow GitHub Actions to create and approve pull requests**. The workflow grants `contents: write` and `pull-requests: write` only to the publishing job; no extra token, signing credentials or automatic approval is configured. GitHub's built-in token creates PR workflow runs that require a maintainer to select **Approve workflows to run** on the PR before CI starts. See [GitHub's token behaviour](https://docs.github.com/en/actions/concepts/security/github_token#when-github_token-triggers-workflow-runs).
