// Prints the desktop smoke scripts worth running for a change:
//
//   node scripts/run-smokes.mjs $(node scripts/smokes-for.mjs)
//   node scripts/smokes-for.mjs src/EditBar.tsx desktop/sync-pull.ts
//
// Without arguments the change is `git diff --name-only origin/main...HEAD`. Build and stage first. This narrows what to
// run while working; it replaces neither the pull request's list nor the nightly suite.
//
// Each rule names the smokes that drive a source area. A file no rule names gets the pull request list
// (`test:desktop:smoke`), never nothing; only files no smoke reads (scripts/ci-changes.mjs, unit tests) get none.
// At most `limit` names are printed, taken from the areas in turn so that each keeps its quickest ones; what is left out
// goes to stderr. A changed smoke script is always printed.
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { desktopRelevant } from './ci-changes.mjs';

const words = (text) => text.split(/\s+/).filter(Boolean);

export const prList = words(JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))
  .scripts['test:desktop:smoke'].split('run-smokes.mjs')[1]).map((name) => name.replace(/^smoke-/, ''));

// Every smoke, quickest first (seconds on a CI runner, December 2026): a rough order, to prefer short ones.
export const bySpeed = words(`thumbnail-text-chain book-status project-lifecycle text-swap asset-drag asset-panel
  quit-new-book book-language mcp-picker source-marks thumbnail-scroll desktop facing-page layout-artwork mcp-pages
  picture-failures presentation-window mac-titlebar photo-captions text-composition updates canvas-artwork network-gate
  panel-hover rendered-vectors canvas-zoom export presentation-startup spread-arrows management-windows resize-sync
  template-library-sync spread-text thumbnail-artwork layout-picture-cache starter-credits ui-round2 ui-polish
  fallback-controls presentation-reload ui-details background markdown-editor photo-render sync-settings inline-editors
  mcp-context template-previews cover-text library page-layouts documents rotate presentation-pictures lightroom mcp
  reorder-motion template-library sync-sending draft files compat-books inline-text layouts quit sync-poll newer-book cover
  calendar-starter starter-pages photo-sets proof sync sync-auto linked-sources document-registration`);

export const areas = [
  // The edit bars.
  [/^src\/((EditBar|CropBar|EditingBar)\.tsx|edit-bar\.ts|useToolbarDrag\.ts)$/, 'photo-captions inline-text inline-editors cover'],
  // Layouts and their family pickers.
  [/^src\/((LayoutFamilyPicker|choice)\.tsx|(layouts|page-selection)\.ts)$/, 'layouts mcp-picker fallback-controls page-layouts facing-page'],
  // The Inspector and its fields.
  [/^src\/((Inspector|Fields|BoxContent|PanelSection|RowTitleField|TemplateSettings|Slider)\.tsx|(inspector|panel)-[^/]+\.ts|panels\.tsx)$/,
    'layouts fallback-controls asset-drag page-layouts photo-captions'],
  // Typing on the page.
  [/^src\/((InlineTextEditor|CaptionField|MarkdownActions)\.tsx|(inline-(text|draft|format|caption|text-frame)|formatted-text)\.ts|dialects\/)/,
    'inline-text photo-captions'],
  // Element editors and what opens them.
  [/^(src\/((ElementEditor|EditPopover)\.tsx|(inline-editors|editor-[a-z-]+|edit-targets|editing)\.ts)|desktop\/host-surfaces\.ts)$/,
    'inline-editors fallback-controls files inline-text'],
  // Crop, turn and placed photos.
  [/^(src\/(CropEditor\.tsx|photo-resolution\.ts|photo-sheet\.ts|rendered-image\.tsx)|desktop\/(photo-(decode|route|sheet)|photos|panel-pixels|rendition-cache)\.ts)$/,
    'rotate photo-captions photo-render rendered-vectors'],
  [/^(src\/Markdown(Window|Find)\.tsx|src\/markdown[a-z-]*\.ts|desktop\/markdown-[a-z-]+\.ts)$/, 'markdown-editor inline-text'],
  // Text flow and typography.
  [/^src\/(text-[a-z-]+\.(d\.ts|ts|js)|(frontmatter|language|fonts)\.ts)$/,
    'text-composition spread-text book-language text-swap cover-text thumbnail-text-chain starter-pages'],
  [/^src\/((cover[a-z-]*|default-cover)\.ts|CoverGuides\.tsx)$/, 'cover cover-text'],
  // PDF and proof export.
  [/^(desktop\/(export[a-z-]*|save-panel)\.ts|src\/(export-errors|proof-sheet|away-originals)\.ts)$/, 'export desktop proof cover rendered-vectors'],
  [/^(src\/(BookCheck\.tsx|(issue-groups|sequence-findings|source-diagnostics|declaration-check)\.ts)|desktop\/(check|check-cache)\.ts)$/,
    'book-status export starter-pages draft fallback-controls'],
  // Sync, before the library and settings rules its files would also match.
  [/(^|\/)sync[a-z-]*\.ts$|^src\/(Sync[A-Za-z]+\.(tsx|css)|pull-summary\.ts)$|^(src|desktop)\/mirror\.ts$/,
    'sync sync-auto sync-sending sync-settings sync-poll library'],
  // What a book that ImageFlow 1.2 saved or synced says, and to which Macs.
  [/^src\/newer-format\.ts$/, 'newer-book compat-books library'],
  [/^(src\/(library\.ts|useBookLibrary\.ts|useLibrary\.ts|book-name\.ts|book-library\.ts|StartWindow\.tsx|StarterPicker\.tsx)|desktop\/book-library\.ts)$/,
    'library documents template-library quit-new-book newer-book'],
  [/^(desktop\/(template-(library|archive|preview)[a-z-]*|released-templates|template-trust)\.ts|src\/(Template(Window|Preview)\.tsx|(template-library-sync|template-preview|starters)\.ts))$/,
    'template-library template-library-sync template-previews'],
  // Opening, saving and closing books.
  [/^(desktop\/(documents|document-actions|persistence|lock-owner|revisions)\.ts|src\/(book-revision|revision-reuse)\.ts)$/,
    'documents project-lifecycle quit desktop'],
  // Agents. The template API topics are bundled into the app for them.
  [/^(desktop\/(mcp-|authoring-|library-tools|import-receipts)|src\/(mcp-|authoring|closest-ids|inspection)|scripts\/build-mcp\.mjs$|docs\/template-api\/)/,
    'mcp mcp-pages mcp-picker mcp-context'],
  [/^(src\/(Presentation[A-Za-z]*\.tsx|presentation-model\.ts|usePresentationZoom\.ts)|desktop\/presentation-windows\.ts)$/,
    'presentation-startup presentation-window presentation-reload presentation-pictures'],
  // Captured pictures of pages: thumbnails and layout previews.
  [/^(src\/(useThumbnailArtwork\.ts|useCanvasArtwork\.ts|ArtworkPreview\.(tsx|css)|(thumbnail-preview|layout-preview|preview-picture|render-budget|capture-sentinel)\.ts)|desktop\/(preview[a-z-]*|background-throttling)\.ts)$/,
    'thumbnail-artwork thumbnail-scroll layout-artwork layout-picture-cache canvas-artwork thumbnail-text-chain'],
  // The book view: scrolling, zooming and what follows resizes.
  [/^src\/((canvas-geometry|useCanvasGestures|useCanvasArtwork|view-anchor|filmstrip-anchor|reveal)\.ts|CanvasHover\.tsx)$/,
    'canvas-zoom canvas-artwork spread-arrows panel-hover resize-sync'],
  [/^src\/(LiveSheetFrame|BookFrame)\.tsx$/, 'ui-round2 presentation-reload canvas-artwork reorder-motion inline-text'],
  [/^src\/((useSpreadReorder|reorder-motion|spread-order|spread-commands|list-selection)\.ts|SpreadBar\.tsx)$/,
    'reorder-motion text-swap spread-arrows ui-polish'],
  // Assets and the files they come from.
  [/^(src\/((Sources|SourceInspector|SourceManager|SourceMarks|SourceBadge|PhotoFilter|PhotoViewMenu|AssetsWindow)\.tsx|(source|asset)-[a-z-]+\.ts|photo-(filter|metadata|sets|view)\.ts|file-(findings|icons)\.ts)|desktop\/(source-|photos-|asset-|provided-|renamed-|materialized-|capture-time|place-zones|file-stamp|leftover-files|proxy-store))/,
    'asset-panel source-marks ui-details asset-drag photo-sets linked-sources files'],
  [/^(desktop\/(lightroom|providers)\/|src\/(LightroomSettings|PhotosSettings)\.tsx$)/, 'lightroom source-marks'],
  [/^(desktop\/network-gate\.ts|viewer\/csp\.ts|src\/network-access\.ts)$/, 'network-gate'],
  [/^(desktop\/(updates|update-environment|update-feed)\.ts|src\/((updates|update-feed)\.ts|useUpdateState\.ts|UpdateNotice\.tsx))$/, 'updates quit'],
  [/^(src\/((SettingsPanel|AgentSettings|AgentStatus)\.tsx|settings\.ts)|desktop\/settings\.ts)$/, 'sync-settings updates mcp-context management-windows'],
  [/^(src\/WindowChrome\.tsx|desktop\/mac-header\.ts|desktop\/native\/|scripts\/(mac-header-state\.mjs|build-mac-header\.mjs|fixtures\/mac-header-state))/,
    'mac-titlebar management-windows'],
  // Shipped samples, test books and fixtures.
  [/^sample\/starter\//, 'starter-pages starter-credits template-previews inline-editors desktop'],
  [/^sample\/calendar\//, 'calendar-starter cover template-previews'],
  [/^sample\/typography\//, 'template-previews'],
  [/^tests\/compat\//, 'compat-books'],
  [/^tests\/fixtures\/spread-starter\//, 'layouts draft rotate photo-render proof layout-artwork inline-text'],
  [/^tests\/fixtures\/field-notes\//, 'desktop book-language spread-text text-composition'],
  [/^tests\/fixtures\/turned\.heic$/, 'linked-sources'],
  [/^scripts\/fixtures\/spread-text\//, 'spread-text'],
  [/^scripts\/(route-fixture\.mjs|fixtures\/route\.)/, 'files fallback-controls linked-sources ui-polish'],
].map(([path, smokes]) => ({ path, smokes: words(smokes) }));

/**
 * The smokes to run for `files` (paths from the repository root), without the `smoke-` prefix in the tables above but
 * with it in the result: `run` holds the changed smoke scripts, the whole pull request list when a file has no rule of
 * its own, and then up to `limit` more, one smoke of each matched area in turn; `dropped` holds the rest.
 */
export function smokesFor(files, { limit = 8 } = {}) {
  const order = (names) => [...names].sort((a, b) => prList.includes(b) - prList.includes(a) || bySpeed.indexOf(a) - bySpeed.indexOf(b));
  const changed = new Set();
  const groups = new Map();
  let fallback = files.length === 0;
  for (const file of files) {
    const script = /^scripts\/smoke-([a-z0-9-]+)\.mjs$/.exec(file)?.[1];
    if (script) { changed.add(script); continue; }
    const matched = areas.filter(({ path }) => path.test(file));
    for (const area of matched) groups.set(area, order(area.smokes));
    // ui-actions.mjs and run-smokes.mjs are every smoke's, so they get the fallback like any file without a rule.
    if (!matched.length && desktopRelevant([file]) && !/^tests\/[^/]+\.test\.ts$/.test(file)) fallback = true;
  }
  // The pull request list is never cut short: it is what such a change would be checked with anyway.
  const run = [...new Set([...changed, ...(fallback ? order(prList) : [])])];
  const always = run.length;
  const rest = [];
  const lists = [...groups.values()];
  for (let at = 0; lists.some((list) => at < list.length); at++) {
    for (const list of lists) {
      const name = list[at];
      if (name === undefined || run.includes(name) || rest.includes(name)) continue;
      (run.length - always < limit ? run : rest).push(name);
    }
  }
  const full = (names) => names.map((name) => 'smoke-' + name);
  return { run: full(run), dropped: full(rest) };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const named = process.argv.slice(2);
  const files = named.length ? named
    : execFileSync('git', ['diff', '--name-only', 'origin/main...HEAD'], { encoding: 'utf8' }).split('\n').filter(Boolean);
  // A branch without a change has nothing to run; smokesFor() itself treats an unknown diff as the pull request list.
  const { run, dropped } = files.length ? smokesFor(files) : { run: [], dropped: [] };
  if (run.length) console.log(run.join(' '));
  else console.error(files.length ? 'No smoke reads these files.' : 'No changed files.');
  if (dropped.length) console.error('Left out (at most 8 beyond the pull request list): ' + dropped.join(' '));
  const known = Object.keys(JSON.parse(readFileSync(new URL('./known-failing-smokes.json', import.meta.url), 'utf8'))).filter((name) => run.includes(name));
  if (known.length) console.error('Known to fail (scripts/known-failing-smokes.json): ' + known.join(' '));
  const visible = ['smoke-inline-editors', 'smoke-mcp-context'].filter((name) => run.includes(name));
  if (visible.length) console.error('Skipped without --visible: ' + visible.join(' '));
}
