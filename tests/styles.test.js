// Run: node --test tests/*.test.js
const test = require("node:test");
const assert = require("node:assert");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");

// app.js puts these on <body>. A rule for a small part that reuses one of the names
// without a parent would style, or hide, the whole page.
test("no bare rule can match the page itself", () => {
  const css = readFileSync(join(__dirname, "../web/styles.css"), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
  const bare = [...css.matchAll(/(?:^|[{},;])\s*([^{},;@]+?)\s*(?=[,{])/g)].map((m) => m[1]).filter((s) => /^\.(closed|home)$/.test(s));
  assert.deepStrictEqual(bare, []);
});
