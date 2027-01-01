import { fileURLToPath } from 'node:url';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// The pages of the app as one build, so that what several of them load is built once. mac/web/build.mjs runs it and says where to, and writes down what each page loads.
const here = fileURLToPath(new URL('.', import.meta.url));

export default defineConfig({
  root: here,
  plugins: [react()],
  build: {
    emptyOutDir: true, manifest: true,
    // Every browser that the app has knows it by itself.
    modulePreload: { polyfill: false },
    rollupOptions: { input: { editor: here + 'editor.html', presentation: here + 'presentation.html', render: here + 'render.html' } },
  },
});
