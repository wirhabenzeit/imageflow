// Runs the app's randomized text-flow checks (scripts/check-flow.mjs, unchanged) in WebKit or in Chromium, and prints
// what each check returned, not only the first failed assertion.
//
//   node spikes/swiftui-webkit/flow-check.mjs webkit      # WKWebView, through Shell's WebKitPage
//   node spikes/swiftui-webkit/flow-check.mjs chromium    # Electron's Chromium, as smoke-draft runs it (ELECTRON=… if needed)
//   … webkit|chromium stress [trials]                      # flow-stress.mjs: book-like styles, failures counted per style
import { spawn } from 'node:child_process';
import { mkdir, writeFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkFlow } from '../../scripts/check-flow.mjs';
import { stressContent, stressPage } from './flow-stress.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const engine = process.argv[2] ?? 'webkit';
const suite = process.argv[3] ?? 'check-flow';

// What checkFlow's page.evaluate calls return, summarised as they come.
function logged(page) {
  return {
    ...page,
    setContent: (...args) => page.setContent(...args),
    addScriptTag: (...args) => page.addScriptTag(...args),
    close: () => page.close(),
    evaluate: async (fn, arg) => {
      const value = await page.evaluate(fn, arg);
      console.log(JSON.stringify(value, (key, v) => Array.isArray(v) && v.length > 12 ? [...v.slice(0, 12), `… ${v.length} in all`] : v));
      return value;
    },
  };
}

/** A Playwright-like app and page backed by one WKWebView (Shell/Sources/WebKitPage). */
function webkitApp() {
  const runner = spawn(join(root, 'spikes/swiftui-webkit/Shell/.build/release/WebKitPage'), [], { stdio: ['pipe', 'pipe', 'inherit'] });
  const replies = createInterface({ input: runner.stdout });
  const waiting = [];
  replies.on('line', (line) => waiting.shift()?.(JSON.parse(line)));
  const send = (request) => new Promise((resolve, reject) => {
    waiting.push((reply) => reply.error ? reject(new Error(reply.error)) : resolve(reply));
    runner.stdin.write(JSON.stringify(request) + '\n');
  });
  let html = '';
  const page = {
    setContent: async (content) => { html = content; await send({ op: 'load', html: '<!doctype html><html><head><meta charset="utf-8">' + content + '</head><body></body></html>' }); },
    addScriptTag: ({ content }) => send({ op: 'eval', script: `const s = document.createElement('script'); s.textContent = ${JSON.stringify(content)}; document.head.append(s); return true;` }),
    evaluate: async (fn, arg) => (await send({ op: 'eval', script: `return await (${fn})(${JSON.stringify(arg)});` })).value,
    close: async () => {},
  };
  return {
    app: { evaluate: async () => {}, waitForEvent: async () => page },
    close: () => runner.stdin.end(),
    html: () => html,
  };
}

async function chromiumApp() {
  const { _electron } = await import('playwright-core');
  const main = join(root, '.build', 'swiftui-webkit', 'flow-main.cjs');
  await mkdir(join(root, '.build', 'swiftui-webkit'), { recursive: true });
  await writeFile(main, "require('electron').app.on('window-all-closed', () => {});\n");
  const electron = process.env.ELECTRON ?? join(root, 'node_modules/electron/dist/Electron.app/Contents/MacOS/Electron');
  const app = await _electron.launch({ executablePath: electron, args: [main] });
  return { app, close: () => app.close() };
}

const target = engine === 'chromium' ? await chromiumApp() : webkitApp();
const app = {
  evaluate: (...args) => target.app.evaluate(...args),
  waitForEvent: async (...args) => logged(await target.app.waitForEvent(...args)),
};
const started = performance.now();
const variants = [
  { name: 'check-flow styles', className: '' },
  { name: 'paragraph margins', className: 'margins' },
  { name: 'margins, 2 columns', className: 'margins', columns: 2 },
  { name: 'margins, justified + hyphens', className: 'margins justify' },
  { name: 'margins, 2 columns, spanning heads', className: 'margins span', columns: 2 },
];
try {
  if (suite === 'stress') {
    const { style, script, source } = await stressContent(root);
    // As checkFlow opens its page: a hidden window in Electron, the one WKWebView in WebKit.
    const opened = target.app.waitForEvent('window');
    await target.app.evaluate(async ({ BrowserWindow }) => {
      const window = new BrowserWindow({ show: false, webPreferences: { sandbox: true } });
      await window.loadURL('about:blank');
    });
    const page = await opened;
    await page.setContent(style);
    await page.addScriptTag({ content: script });
    const report = await page.evaluate(stressPage, { source, variants, trials: Number(process.argv[4] ?? 80) });
    for (const [name, { issues, placed, ms, clip }] of Object.entries(report)) {
      if (clip) console.log('  first clipped character', JSON.stringify(clip));
      const text = Object.entries(issues).map(([issue, count]) => `${issue} ×${count}`).join(', ') || 'ok';
      console.log(`${engine.padEnd(8)} ${name.padEnd(36)} ${String(ms).padStart(6)} ms  chars placed ${String(placed).padStart(7)}  ${text}`);
    }
    await page.close();
  } else {
    await checkFlow(app, root);
    console.log(`${engine}: all flow checks passed in ${Math.round(performance.now() - started)} ms`);
  }
} catch (error) {
  console.log(`${engine}: ${error.message.split('\n')[0]}`);
  process.exitCode = 1;
} finally {
  await target.close();
}
