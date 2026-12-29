// Small documents that single out what differs between the engines: node quirks.mjs
import { chromium } from 'playwright-core';
import { writeFileSync } from 'node:fs';
import { call } from './call.mjs';
const p = (n, css = '') => `<p style="margin:0 0 10px;${css}">${'word '.repeat(n)}</p>`;
const h = (css) => `<h2 style="column-span:all;margin:0 0 8px;font:10px/12px Arial;color:#c00;${css}">Heading</h2>`;
const box = (inner, columns) => `<div style="position:relative;width:300px;height:180px;margin:0 20px 20px 0;float:left;font:14px/20px Arial;column-gap:10px;column-count:${columns};column-fill:auto;overflow:hidden">${inner}</div>`;
const last = `const t = (s) => { const r = document.createRange(); r.selectNodeContents(q(s)); return [...r.getClientRects()]; }; return Math.min(...t('h2').map((r) => r.top)) - Math.max(...t('p').map((r) => r.bottom))`;
const ways = {
  'as the starter template': (c) => box(p(12) + h('') + p(12), c),
  'margin moved to the heading': (c) => box(p(12, 'margin:0') + h('margin-top:10px') + p(12), c),
  'margin made padding': (c) => box(p(12, 'margin:0;padding-bottom:10px') + h('') + p(12), c),
  'column-span: none': (c) => box(p(12) + h('column-span:none') + p(12), c),
};
const docs = {
  ...Object.fromEntries([1, 2].flatMap((c) => Object.entries(ways).map(([name, make]) => [`gap above a heading, ${c} column(s), ${name}`, [make(c), last]]))),
  'hyphenation (en)': [`<div lang="en" style="width:1px;font:14px Arial;hyphens:auto">${'harbour alternatives ferry tidied leaving photographs mountains reading'.split(' ').map((w) => `<p>${w}</p>`).join('')}</div>`, `
    return [...document.querySelectorAll('p')].map((e) => { let s = '', top; const r = document.createRange(), t = e.firstChild; for (let i = 0; i < t.length; i++) { r.setStart(t, i); r.setEnd(t, i + 1); const y = [...r.getClientRects()].at(-1).top; if (top !== undefined && y > top + 2) s += '-'; top = y; s += t.data[i]; } return s; }).join(' ')`],
  'hyphenation (de)': [`<div lang="de" style="width:1px;font:14px Arial;hyphens:auto">${'Hafenmauer Fotobuch Bergwanderung Schifffahrt Küstenstraße'.split(' ').map((w) => `<p>${w}</p>`).join('')}</div>`, `
    return [...document.querySelectorAll('p')].map((e) => { let s = '', top; const r = document.createRange(), t = e.firstChild; for (let i = 0; i < t.length; i++) { r.setStart(t, i); r.setEnd(t, i + 1); const y = [...r.getClientRects()].at(-1).top; if (top !== undefined && y > top + 2) s += '-'; top = y; s += t.data[i]; } return s; }).join(' ')`],
  'CSS known': ['', `return ['text-wrap:balance','text-wrap:pretty','hyphenate-limit-chars:6 3 3','hanging-punctuation:first','text-box-trim:trim-both','initial-letter:3','anchor-name:--a','corner-shape:squircle','field-sizing:content','background:paint(x)','mask-image:none','-webkit-line-clamp:2','font-variant-emoji:text','reading-flow:flex-visual','width:stretch','text-spacing-trim:normal','zoom:0.5'].filter((d) => !CSS.supports(d)).join(', ')`],
};
const run = (html, body) => `(() => { const host = document.createElement('div'); host.style.cssText = 'position:fixed;left:0;top:0;background:#fff;color:#000'; host.innerHTML = ${JSON.stringify(html)}; document.body.append(host); const q = (s) => host.querySelector(s); const document_ = document; const value = (() => { const document = { querySelectorAll: (s) => host.querySelectorAll(s), createRange: () => document_.createRange() }; ${body} })(); host.remove(); return typeof value === 'number' ? Math.round(value * 100) / 100 : value; })()`;
await call('open', { book: 'spread-starter' });
const { previews } = await call('drawing');
const script = `(async () => JSON.stringify({ all: [${Object.values(docs).map(([a, b]) => run(a, b)).join(',')}] }))()`;
const webkit = (await call('preview', { url: Object.values(previews)[0], script })).report.all;
const browser = await chromium.launch({ channel: 'chrome' }), page = await browser.newPage();
await page.setContent('<!doctype html><body></body>');
const chrome = JSON.parse(await page.evaluate(script)).all;
// The same boxes as pictures: top row one column, bottom row two → out/shots/spanner.{webkit,chrome}.png
const sheet = `<div style="width:1300px;background:#fff">${[1, 2].flatMap((c) => Object.values(ways).map((w) => w(c))).join('')}</div>`;
const paint = `(async () => { const d = document.createElement('div'); d.style.cssText = 'position:fixed;left:0;top:0;z-index:99;color:#000;background:#fff'; d.innerHTML = ${JSON.stringify(sheet)}; document.body.append(d); await new Promise((r) => setTimeout(r, 200)); return JSON.stringify({ rect: [0, 0, 1300, 400] }); })()`;
writeFileSync('out/shots/spanner.webkit.png', Buffer.from((await call('preview', { url: Object.values(previews)[0], width: 1300, height: 400, script: paint })).png, 'base64'));
await page.setViewportSize({ width: 1300, height: 400 }); await page.evaluate(paint); await page.screenshot({ path: 'out/shots/spanner.chrome.png' });
await browser.close();
Object.keys(docs).forEach((name, i) => console.log(`${name}\n  webkit ${webkit[i]}\n  chrome ${chrome[i]}`));
