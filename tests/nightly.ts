/**
 * The options of a test that runs only in the full run (`npm run test:unit:full`, nightly), and is listed as skipped in a
 * pull request's: `test('…', nightly, async (t) => …)`. For a case whose area keeps a faster or more basic test there,
 * when it opens books, starts the compiler or otherwise takes a second or more on a CI runner. A test that guards a
 * user's data, or is the only one of its feature, runs every time.
 */
export const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };
