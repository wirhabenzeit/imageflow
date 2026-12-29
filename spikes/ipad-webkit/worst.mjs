// The sheets with the most pixels off, side by side: WebKit, Chrome, difference → out/shots/worst.png
import { chromium } from 'playwright-core';
import { readFileSync, writeFileSync } from 'node:fs';
const r = JSON.parse(readFileSync('out/parity/report.json')).filter((e) => !e.error).sort((a, b) => b.pixels.off - a.pixels.off).slice(0, 4);
const src = (e, n) => 'data:image/png;base64,' + readFileSync(`out/parity/${e.book}/${e.sheet}.${n}.png`, 'base64');
const b = await chromium.launch({ channel: 'chrome' }), p = await b.newPage({ viewport: { width: 2000, height: 800 } });
await p.setContent('<body style="margin:0;background:#c0f">' + r.map((e) => `<div style="display:flex;gap:4px;margin-bottom:4px"><img width=664 src="${src(e, 'webkit')}"><img width=664 src="${src(e, 'chrome')}"><div style="position:relative;isolation:isolate"><img width=664 src="${src(e, 'webkit')}"><img width=664 style="position:absolute;left:0;mix-blend-mode:difference" src="${src(e, 'chrome')}"></div></div>`).join(''));
writeFileSync('out/shots/worst.png', await p.screenshot({ fullPage: true }));
await b.close();
