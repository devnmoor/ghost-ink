import { defineConfig } from "vite";

// Served from GitHub Pages at https://devnmoor.github.io/ghost-ink/ by default.
// Set VITE_BASE=/ when hosting at a domain root (Vercel, Netlify, a custom domain).
export default defineConfig({
  base: process.env.VITE_BASE ?? "/ghost-ink/",
  build: { target: "es2022", sourcemap: true },
});
