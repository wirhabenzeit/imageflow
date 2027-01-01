// Decides whether a change needs the Swift tests, which need a Mac. `npm run test:pr` runs them then (scripts/local-mac-tests.mjs), and the `check` job of CI says if their result
// is missing on a pull request (scripts/local-status-notice.mjs). Anything unexpected runs them: skipping is only for a known-safe diff.

// The native app's Swift package (`mac/ImageFlow.xctestplan`): its libraries hold a user's book, so every change
// to them is tested before it merges. Outside `mac/` its tests read the installed esbuild. The same suite tests the helper that agents start
// (`mac/AgentHelper`, a package of its own that builds on this one). scripts/mac-suites.mjs has its steps and this file decides it.
// It also compiles the app (mac/build.sh), so what that reads counts as well: its pages (mac/web), and the scripts that say what the app is called, which version it has and
// what its pages and the app say to each other,
// and builds the portable modules for iPadOS (mac/check-ios.mjs), so a change to that check runs it.
const swiftFiles = [/^mac\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^mac\/(?:(?:build|bundle)\.sh|(?:identity|acknowledgements|update-key|check-ios)\.mjs|Info\.plist|ImageFlow\.xctestplan)$/, /^mac\/(?:Config|entitlements|web|ImageFlow\.xcodeproj)\//, /^mac\/AgentHelper\/(?:Package\.(?:swift|resolved)$|Sources\/|Tests\/)/, /^package-lock\.json$/,
  /^scripts\/(?:ci-changes|local-mac-tests|mac-suites|mac-identity|generate-version|generate-page-protocol|page-protocol-swift|released-templates|template-hash)\.mjs$/];

export function swiftRelevant(files) {
  return files.length === 0 || files.some((file) => swiftFiles.some((pattern) => pattern.test(file)));
}

/**
 * The suites that a change needs, `{ swift }`. `git` runs a git command and returns what it prints. `base` is a commit, and `head` one too, or undefined for the files as they are
 * in the checkout. If git cannot tell what changed, all are needed.
 */
export function neededSuites({ git, base, head }) {
  try {
    const lines = (...args) => git(...args).split('\n').filter(Boolean), start = git('merge-base', base, head ?? 'HEAD').trim();
    const files = lines('diff', '--name-only', start, ...(head ? [head] : [])).concat(head ? [] : lines('ls-files', '--others', '--exclude-standard'));
    // No change at all needs nothing; `swiftRelevant` takes an empty list for one that could not be read.
    return { swift: files.length > 0 && swiftRelevant(files), files: files.length };
  } catch (error) { return { swift: true, unread: error instanceof Error ? error.message : String(error) }; }
}
