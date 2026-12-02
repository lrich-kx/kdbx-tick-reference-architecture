import { defineConfig } from 'vite';

// base './' so the build works from any directory: the docs site, or viz.sh's server
export default defineConfig({
  base: './',
  build: { outDir: 'dist', emptyOutDir: true },
  test: { include: ['test/**/*.test.ts'] },
});
