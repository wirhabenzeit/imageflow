import { fileURLToPath } from 'node:url';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// Builds the viewer's static files into viewer/dist, which the Worker serves (worker.ts, wrangler.jsonc): the viewer's
// page, and the render origin's bridge and frame page. public/sw.js is copied as it is, so its address never changes.
const here = fileURLToPath(new URL('.', import.meta.url));
const src = fileURLToPath(new URL('../src/', import.meta.url));
const shim = fileURLToPath(new URL('./desktop-shim.ts', import.meta.url));

export default defineConfig({
  root: here,
  envDir: here,
  plugins: [react(), {
    // The renderer imports its origins from src/desktop.ts; in the browser they are the viewer's (desktop-shim.ts).
    name: 'desktop-shim',
    enforce: 'pre',
    resolveId(source, importer) {
      if (source === './desktop' && importer?.startsWith(src)) return shim;
    },
  }],
  build: {
    outDir: 'dist', emptyOutDir: true,
    rollupOptions: { input: { index: here + 'index.html', bridge: here + 'bridge.html', frame: here + 'frame.html' } },
  },
});
