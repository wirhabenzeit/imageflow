// The reporter behind `node scripts/test-unit.mjs --timings`: once the run is over it prints the time of each test file and
// of the slowest tests, and with IMAGEFLOW_TEST_TIMINGS=<file> also writes every test (file, name, ms, outcome) as JSON.
import { writeFileSync } from 'node:fs';
import { basename } from 'node:path';

const seconds = (ms) => (ms / 1000).toFixed(2).padStart(8) + ' s  ';

export default async function* timings(source) {
  const tests = [];
  const files = new Map();
  for await (const { type, data } of source) {
    if (type !== 'test:pass' && type !== 'test:fail') continue;
    if (!data.file || data.details?.type === 'suite') continue;
    const file = basename(data.file).replace(/\.mjs$/, '');
    const ms = data.details?.duration_ms ?? 0;
    const outcome = type === 'test:fail' ? 'failed' : data.skip !== undefined ? 'skipped' : 'passed';
    tests.push({ file, name: data.name, nesting: data.nesting, ms, outcome });
    if (data.nesting === 0) files.set(file, (files.get(file) ?? 0) + ms);
  }
  // The sum of a file's tests: what it takes to load the file comes on top, so a run is compared with a run, not with this.
  yield '\nTime in the tests of each file (slowest first)\n';
  for (const [file, ms] of [...files].sort((a, b) => b[1] - a[1]).slice(0, 60)) yield seconds(ms) + file + '\n';
  yield '\nSlowest tests\n';
  for (const { file, name, ms } of tests.filter((test) => test.nesting === 0).sort((a, b) => b.ms - a.ms).slice(0, 100)) {
    yield seconds(ms) + file + ': ' + name + '\n';
  }
  if (process.env.IMAGEFLOW_TEST_TIMINGS) writeFileSync(process.env.IMAGEFLOW_TEST_TIMINGS, JSON.stringify(tests, null, 1));
}
