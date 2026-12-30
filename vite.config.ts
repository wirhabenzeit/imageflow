import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// Builds the render frames and the presentation of the native app into dist/ (src/main.tsx).
export default defineConfig({ plugins: [react()] });
