// Run: node --test tests/*.test.js
const test = require("node:test");
const eq = require("node:assert").deepStrictEqual;
const { parse, inline, highlight } = require("../web/markdown.js");
const T = (text) => ({ type: "text", text });

test("headings, rules and paragraphs", () => {
  eq(parse("# Hi\nline one\nline two\n\n---\nend"), [
    { type: "heading", level: 1, text: "Hi" },
    { type: "paragraph", text: "line one\nline two" },
    { type: "rule" }, { type: "paragraph", text: "end" }]);
});
test("a half-written code block still shows as code", () => {
  eq(parse("```js\nlet a = 1;\n\n# no"), [{ type: "code", lang: "js", text: "let a = 1;\n\n# no", closed: false }]);
  eq(parse("```\nx\n```\nafter").length, 2);
});
test("a lone dash at the end waits for its text", () => {
  eq(parse("- one\n- ").at(0).items.length, parse("- one\n-").at(0).items.length + 1);
  eq(parse("- one\n-")[0].items[0].blocks, [{ type: "paragraph", text: "one" }]);
  eq(parse("-").length, 1);
});
test("nested lists and tasks", () => {
  const [l] = parse("1. one\n   - a\n   - b\n2. two\n\n   more");
  eq(l.items.length, 2);
  eq(l.items[0].blocks[1].items.length, 2);
  eq(l.items[1].blocks.length, 2);
  eq(parse("- [x] done\n- [ ] todo")[0].items.map((i) => i.checked), [true, false]);
});
test("numbering survives a code block between items", () => {
  const b = parse("1. a\n\n```\nx\n```\n\n2. b");
  eq([b[0].start, b[2].start], [1, 2]);
});
test("tables", () => {
  const [t] = parse("| A | B |\n|:--|--:|\n| 1 | `x|y` |\n| 2 |");
  eq(t.align, ["left", "right"]);
  eq(t.rows, [["1", "`x|y`"], ["2", ""]]);
});
test("inline styles", () => {
  eq(inline("a **b *c*** d").map((t) => t.type), ["text", "strong", "text"]);
  eq(inline("snake_case_name and 2 * 3 * 4"), [T("snake_case_name and 2 * 3 * 4")]);
  eq(inline("`**raw**`"), [{ type: "code", text: "**raw**" }]);
});
test("links are limited to safe addresses and images are never loaded", () => {
  eq(inline("[x](javascript:alert(1))"), [T("x")]);
  eq(inline("![pic](https://a.b/c.png)")[0].type, "link");
  eq(inline("see https://a.b/c.")[1].url, "https://a.b/c");
});
test("unfinished markup stays readable while streaming", () => {
  eq(inline("this is **bol"), [T("this is **bol")]);
});
test("highlight never changes the code", () => {
  for (const [code, lang] of [["def f(x): # hi\n  return 'a' + \"b", "python"], ["let a = `x`; // c\n/* open", "js"], ["SELECT 1 -- c", "sql"]])
    eq(highlight(code, lang).map((p) => p[1]).join(""), code);
});
test("long input parses quickly", () => {
  const t0 = Date.now();
  parse("- a **b** `c`\n".repeat(5000)).length; inline("*a _b ".repeat(3000));
  if (Date.now() - t0 > 2000) throw new Error("too slow: " + (Date.now() - t0));
});
