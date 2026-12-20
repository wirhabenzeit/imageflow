// The render app and the book's data name their origins as Electron does (`imageflow://render`). What is served to a
// browser says where they are here, the same for the render server (editor-server.mjs) and the app's hidden pages
// (backend.ts, app-frames.ts).

/** @param {{ editorOrigin: string, renderOrigin: string }} origins */
export function rewriteText(text, { editorOrigin, renderOrigin }) {
  return text
    .replaceAll('imageflow://editor/', editorOrigin + '/')
    .replaceAll('imageflow://editor', editorOrigin)
    .replaceAll('imageflow://render', renderOrigin);
}

// Only whole-string URL values are rewritten. A user's caption or title that merely contains
// "imageflow://render" must never be mangled, so JSON payloads rewrite strings that ARE such a URL, not
// every occurrence anywhere in the text.
export function rewriteJsonUrls(value, origins, depth = 0) {
  if (typeof value === 'string') return value.startsWith('imageflow://') ? rewriteText(value, origins) : value;
  if (!value || typeof value !== 'object' || depth > 64) return value;
  if (Array.isArray(value)) return value.map((item) => rewriteJsonUrls(item, origins, depth + 1));
  const out = {};
  for (const [key, item] of Object.entries(value)) out[key] = rewriteJsonUrls(item, origins, depth + 1);
  return out;
}

/** The body of a render response as it is served: text of it says where the origins are, anything else is as it was. */
export function rewriteRenderBody(pathname, contentType, body, origins) {
  const type = contentType.toLowerCase();
  const textual = type.startsWith('text/') || type.includes('json') || type.includes('javascript') ||
    type.includes('xml') || /\/data$/.test(pathname) || /\.(js|css|json|html|svg)$/i.test(pathname);
  if (!textual || !body.length) return body;
  if (type.includes('json')) {
    // Rewrite URL values, never arbitrary user text inside the payload.
    try {
      return Buffer.from(JSON.stringify(rewriteJsonUrls(JSON.parse(body.toString('utf8')), origins)), 'utf8');
    } catch {
      return Buffer.from(rewriteText(body.toString('utf8'), origins), 'utf8');
    }
  }
  // Code and markup assets reference the origins as URLs by design; rewrite them textually.
  return Buffer.from(rewriteText(body.toString('utf8'), origins), 'utf8');
}

/** A built script as it is served: the origins it spells out, and how it tells that it is the render app.
 * @param {string} source
 * @param {{ editorOrigin: string, renderOrigin: string }} origins */
export function rewriteBundle(source, { editorOrigin, renderOrigin }) {
  let output = source;
  output = output.replaceAll('"imageflow://render"', JSON.stringify(renderOrigin));
  output = output.replaceAll("'imageflow://render'", JSON.stringify(renderOrigin));
  output = output.replaceAll('"imageflow://editor/"', JSON.stringify(editorOrigin + '/'));
  output = output.replaceAll("'imageflow://editor/'", JSON.stringify(editorOrigin + '/'));
  // The minified desktop chunk writes `renderOrigin = scheme + "://render"` from `const scheme = "imageflow"`.
  output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/render"/g, JSON.stringify(renderOrigin));
  output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/editor\/"/g, JSON.stringify(editorOrigin + '/'));
  // The entry chunk chooses the render app by hostname (`render` / `thumbs`) in Electron.
  output = output.replace(/(?:window\.)?location\.hostname\s*===\s*["']render["']/g, 'window.location.origin===' + JSON.stringify(renderOrigin));
  return output;
}
