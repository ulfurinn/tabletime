// Asset build: esbuild bundles js/app.js, and Sass compiles css/app.scss.
//
//   node build.mjs           one-off development build
//   node build.mjs --watch   rebuild on change (the Phoenix dev watcher)
//   node build.mjs --deploy  minified production build
import path from "node:path";
import esbuild from "esbuild";
import { sassPlugin } from "esbuild-sass-plugin";

const args = process.argv.slice(2);
const watch = args.includes("--watch");
const deploy = args.includes("--deploy");

// Phoenix's JS lives in deps/, and the hooks of colocated LiveView components
// are compiled into _build/<env>/phoenix-colocated. The dev watcher passes
// both through NODE_PATH; outside it, fall back to the conventional paths.
const mixEnv = process.env.MIX_ENV || "dev";
const nodePaths = process.env.NODE_PATH
  ? process.env.NODE_PATH.split(path.delimiter)
  : ["../deps", `../_build/${mixEnv}`];

const opts = {
  entryPoints: ["js/app.js", "css/app.scss"],
  bundle: true,
  logLevel: "info",
  target: "es2022",
  outdir: "../priv/static/assets",
  external: ["/fonts/*", "/images/*"],
  alias: { "@": "." },
  nodePaths,
  loader: {
    // Add loaders for images/fonts/etc, e.g. ".svg": "file"
  },
  plugins: [sassPlugin()],
  define: {
    "process.env.NODE_ENV": JSON.stringify(deploy ? "production" : "development"),
  },
  ...(deploy ? { minify: true } : {}),
  ...(watch ? { sourcemap: "inline" } : {}),
};

if (watch) {
  const ctx = await esbuild.context(opts);
  await ctx.watch();
  // Exit when Phoenix closes our stdin, so the watcher doesn't outlive the server.
  process.stdin.on("close", () => process.exit(0));
  process.stdin.resume();
} else {
  await esbuild.build(opts);
}
