/// WebKit's PDF drops a gradient's alpha when it varies: it writes the colours as a plain shading, so a scrim that
/// fades from clear to `rgba(0,0,0,.45)` prints solid black (transparency.mjs). A constant alpha survives, and so does an
/// image with alpha, which WebKit writes with a soft mask, as Chromium writes such a gradient. So before printing, every
/// CSS `linear-gradient` background with a translucent stop is drawn on a canvas, same gradient line and stops, and
/// swapped in as a PNG. What this cannot redraw and would print wrongly (radial and conic gradients, masks, SVG gradients
/// with `stop-opacity`) is reported. Run with callAsyncJavaScript; returns `{ flattened, unhandled }`.
let flattenTranslucentGradients = #"""
const pages = [...document.querySelectorAll('.if-print-page')];
const unhandled = [];
let flattened = 0;
const describe = (element) => (element.className && typeof element.className === 'string' ? element.tagName.toLowerCase() + '.' + element.className.trim().split(/\s+/).join('.') : element.tagName.toLowerCase());

// Top-level comma split, ignoring commas inside parentheses.
function split(text) {
  const parts = [];
  let depth = 0, start = 0;
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '(') depth++;
    else if (text[i] === ')') depth--;
    else if (text[i] === ',' && depth === 0) { parts.push(text.slice(start, i).trim()); start = i + 1; }
  }
  parts.push(text.slice(start).trim());
  return parts;
}
const alphaOf = (color) => {
  if (color === 'transparent') return 0;
  const m = /^rgba?\((.*)\)$/.exec(color);
  if (!m) return 1;
  const parts = m[1].includes('/') ? m[1].split('/').map((s) => s.trim()) : null;
  if (parts) return parts[1].endsWith('%') ? parseFloat(parts[1]) / 100 : parseFloat(parts[1]);
  const values = m[1].split(',');
  return values.length === 4 ? parseFloat(values[3]) : 1;
};
const translucent = (text) => (text.match(/rgba?\([^)]*\)|transparent/g) ?? []).some((color) => alphaOf(color) < 1);

// A linear-gradient() as canvas needs it: the angle (CSS: 0deg points up, clockwise) and stops at 0..1, with the
// positions CSS fills in where none are given. Null for what this does not handle (colour hints, other units).
function linear(args, width, height) {
  const parts = split(args);
  let angle = Math.PI;
  const first = parts[0];
  const units = { deg: Math.PI / 180, grad: Math.PI / 200, rad: 1, turn: 2 * Math.PI };
  const angled = /^(-?[\d.]+)(deg|grad|rad|turn)$/.exec(first);
  if (angled) { angle = parseFloat(angled[1]) * units[angled[2]]; parts.shift(); }
  else if (first.startsWith('to ')) {
    const words = first.slice(3).split(/\s+/);
    const sx = words.includes('right') ? 1 : words.includes('left') ? -1 : 0;
    const sy = words.includes('bottom') ? 1 : words.includes('top') ? -1 : 0;
    // A corner: the gradient line is perpendicular to the diagonal between the two other corners.
    angle = sx && sy ? Math.atan2(sx * height, -sy * width) : Math.atan2(sx, -sy);
    parts.shift();
  }
  const length = Math.abs(width * Math.sin(angle)) + Math.abs(height * Math.cos(angle));
  const stops = [];
  for (const part of parts) {
    const m = /^((?:rgba?|hsla?|color)\([^)]*\)|#[0-9a-f]+|[a-z]+)\s*(.*)$/i.exec(part);
    if (!m) return null;
    const positions = m[2] ? m[2].split(/\s+/) : [];
    const at = positions.map((p) => p.endsWith('%') ? parseFloat(p) / 100 : p.endsWith('px') ? parseFloat(p) / length : NaN);
    if (at.some(Number.isNaN)) return null;
    if (!at.length) stops.push({ color: m[1] });
    for (const position of at) stops.push({ color: m[1], position });
  }
  if (stops.length < 2) return null;
  // CSS's fix-up: the first and last stops default to 0 and 1, positions never go back, missing ones are spread evenly.
  stops[0].position ??= 0;
  stops[stops.length - 1].position ??= 1;
  for (let i = 1; i < stops.length; i++) if (stops[i].position !== undefined) stops[i].position = Math.max(stops[i].position, stops[i - 1].position);
  for (let i = 1; i < stops.length; i++) {
    if (stops[i].position !== undefined) continue;
    let j = i;
    while (stops[j].position === undefined) j++;
    const from = stops[i - 1].position, to = stops[j].position;
    for (let k = i; k < j; k++) stops[k].position = from + (to - from) * (k - i + 1) / (j - i + 1);
  }
  return { angle, length, stops };
}

async function draw(gradient, width, height) {
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(width));
  canvas.height = Math.max(1, Math.round(height));
  const g = canvas.getContext('2d');
  const dx = Math.sin(gradient.angle) * gradient.length / 2, dy = -Math.cos(gradient.angle) * gradient.length / 2;
  const fill = g.createLinearGradient(canvas.width / 2 - dx, canvas.height / 2 - dy, canvas.width / 2 + dx, canvas.height / 2 + dy);
  for (const stop of gradient.stops) fill.addColorStop(Math.min(1, Math.max(0, stop.position)), stop.color);
  g.fillStyle = fill;
  g.fillRect(0, 0, canvas.width, canvas.height);
  const url = canvas.toDataURL('image/png');
  const image = new Image();
  image.src = url;
  await image.decode();
  return url;
}

for (const page of pages) {
  for (const element of page.querySelectorAll('*')) {
    const style = getComputedStyle(element);
    if (style.maskImage && style.maskImage !== 'none' && /gradient\(/.test(style.maskImage)) unhandled.push(describe(element) + ': mask-image gradient');
    if (element instanceof SVGStopElement && parseFloat(style.stopOpacity) < 1) unhandled.push('svg gradient with stop-opacity');
    const layers = style.backgroundImage === 'none' ? [] : split(style.backgroundImage);
    if (!layers.some((layer) => /gradient\(/.test(layer) && translucent(layer))) continue;
    const rect = element.getBoundingClientRect();
    // The background fills the border box when it has the default size, position and repeat.
    const sizes = split(style.backgroundSize), positions = split(style.backgroundPosition);
    const repeats = split(style.backgroundRepeat), origins = split(style.backgroundOrigin);
    let changed = false;
    const replaced = [];
    for (const [i, layer] of layers.entries()) {
      const linearMatch = /^linear-gradient\((.*)\)$/.exec(layer);
      if (!/gradient\(/.test(layer) || !translucent(layer)) { replaced.push(layer); continue; }
      const gradient = linearMatch && ['auto', 'auto auto'].includes(sizes[i % sizes.length]) && ['0% 0%', '0px 0px'].includes(positions[i % positions.length])
        ? linear(linearMatch[1], element.offsetWidth || rect.width, element.offsetHeight || rect.height) : null;
      if (!gradient) { unhandled.push(describe(element) + ': ' + layer.slice(0, 60)); replaced.push(layer); continue; }
      replaced.push('url("' + await draw(gradient, element.offsetWidth || rect.width, element.offsetHeight || rect.height) + '")');
      changed = true;
      flattened++;
    }
    if (!changed) continue;
    // Only the redrawn layers change size, repeat and origin: each covers the border box once, as it was drawn.
    const drawn = replaced.map((layer) => layer.startsWith('url("data:image/png'));
    element.style.backgroundImage = replaced.join(', ');
    element.style.backgroundSize = drawn.map((d, i) => d ? '100% 100%' : sizes[i % sizes.length]).join(', ');
    element.style.backgroundRepeat = drawn.map((d, i) => d ? 'no-repeat' : repeats[i % repeats.length]).join(', ');
    element.style.backgroundOrigin = drawn.map((d, i) => d ? 'border-box' : origins[i % origins.length]).join(', ');
  }
}
await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
return JSON.stringify({ flattened, unhandled: [...new Set(unhandled)] });
"""#
