import { fileURLToPath } from 'node:url';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// Builds the viewer's static files into viewer/dist, which the Worker serves (worker.ts, wrangler.jsonc): the viewer's
// page, and the render origin's bridge and frame page. public/sw.js is copied as it is, so its address never changes.
const here = fileURLToPath(new URL('.', import.meta.url));

export default defineConfig({
  root: here,
  envDir: here,
  plugins: [react()],
  build: {
    outDir: 'dist', emptyOutDir: true,
    rollupOptions: { input: { index: here + 'index.html', bridge: here + 'bridge.html', frame: here + 'frame.html' } },
  },
});
