import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  resolve: { symlinks: false }, // tidecloak-js is linked from a local checkout
  build: { outDir: "__REL_TO_SERVER_POSIX__/wwwroot", emptyOutDir: true }, // the server's web root
});
