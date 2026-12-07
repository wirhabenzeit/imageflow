import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';

// Serves this folder at http://localhost:5173 and lets it import the app's renderer from ../../src.
const here = fileURLToPath(new URL('.', import.meta.url));
const src = fileURLToPath(new URL('../../src/', import.meta.url));
const shim = fileURLToPath(new URL('./desktop-shim.ts', import.meta.url));

export default defineConfig({
  root: here,
  envDir: here,
  plugins: [{
    // The renderer imports its origins from src/desktop.ts; in the browser they are this page's (desktop-shim.ts).
    name: 'desktop-shim',
    enforce: 'pre',
    resolveId(source, importer) {
      if (source === './desktop' && importer?.startsWith(src)) return shim;
    },
    // Two message checks in render.tsx name the editor's origin literally instead of through editorURL.
    transform(code, id) {
      if (id === src + 'render.tsx') return code.replaceAll("'imageflow://editor'", 'editorURL.slice(0, -1)');
    },
  }],
  server: { port: 5173, strictPort: true, fs: { allow: [fileURLToPath(new URL('../..', import.meta.url))] } },
});
