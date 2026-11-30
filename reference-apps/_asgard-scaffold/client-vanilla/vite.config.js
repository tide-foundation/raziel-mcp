import { defineConfig } from "vite";

export default defineConfig({
  resolve: { symlinks: false }, // tidecloak-js is linked from a local checkout
  build: { outDir: "__REL_TO_SERVER_POSIX__/wwwroot", emptyOutDir: true }, // the server's web root
});
