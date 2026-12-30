// Small Markdown parser and renderer. No dependencies.
// parse() returns plain data (easy to test); render() builds DOM nodes with
// textContent only, so nothing a model writes can run as HTML.
(function (root) {
  const RE = {
    fence: /^ {0,3}(`{3,}|~{3,})\s*([^`\s]*)[^`]*$/,
    heading: /^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$/,
    rule: /^ {0,3}([-*_])(\s*\1){2,}\s*$/,
    quote: /^ {0,3}>\s?(.*)$/,
    item: /^(\s*)([-*+]|\d{1,9}[.)])(\s+)(.*)$/,
    tableRule: /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/,
  };

  function splitRow(line) {
    const cells = [];
    let cell = "", code = false;
    const s = line.trim().replace(/^\|/, "");
    for (let i = 0; i < s.length; i++) {
      if (s[i] === "\\" && s[i + 1] === "|") { cell += "|"; i++; continue; }
      if (s[i] === "`") code = !code;
      if (s[i] === "|" && !code) { cells.push(cell.trim()); cell = ""; continue; }
      cell += s[i];
    }
    if (cell.trim()) cells.push(cell.trim());
    return cells;
  }

  function isTableStart(lines, i) {
    return lines[i].includes("|") && i + 1 < lines.length &&
      lines[i + 1].includes("-") && lines[i + 1].includes("|") && RE.tableRule.test(lines[i + 1]);
  }

  function startsBlock(lines, i) {
    const l = lines[i];
    return RE.fence.test(l) || RE.heading.test(l) || RE.rule.test(l) || RE.quote.test(l) ||
      RE.item.test(l) || isTableStart(lines, i);
  }

  function parse(text) {
    const lines = String(text).replace(/\r\n?/g, "\n").replace(/\t/g, "    ").split("\n");
    // A lone dash at the end is a bullet that is still being written.
    if (lines.length > 1 && /^\s*[-*+]$/.test(lines[lines.length - 1])) lines.pop();
    return parseLines(lines);
  }

  function parseLines(lines) {
    const out = [];
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      let m;
      if (!line.trim()) { i++; continue; }

      if ((m = RE.fence.exec(line))) {
        const mark = m[1], body = [];
        const indent = line.length - line.trimStart().length;
        let closed = false;
        i++;
        while (i < lines.length) {
          const t = lines[i].trim();
          if (t.length >= mark.length && t === mark[0].repeat(t.length)) { closed = true; i++; break; }
          body.push(lines[i].slice(Math.min(indent, lines[i].length - lines[i].trimStart().length)));
          i++;
        }
        out.push({ type: "code", lang: m[2], text: body.join("\n"), closed });
        continue;
      }
      if ((m = RE.heading.exec(line))) {
        out.push({ type: "heading", level: m[1].length, text: m[2] });
        i++; continue;
      }
      if (RE.rule.test(line)) { out.push({ type: "rule" }); i++; continue; }

      if (RE.quote.test(line)) {
        const body = [];
        while (i < lines.length && lines[i].trim() && (m = RE.quote.exec(lines[i]))) { body.push(m[1]); i++; }
        out.push({ type: "quote", blocks: parseLines(body) });
        continue;
      }
      if (isTableStart(lines, i)) {
        const head = splitRow(line);
        const align = splitRow(lines[i + 1]).map((c) =>
          /^:-+:$/.test(c) ? "center" : /^-+:$/.test(c) ? "right" : "left");
        const rows = [];
        i += 2;
        while (i < lines.length && lines[i].trim() && lines[i].includes("|")) {
          const row = splitRow(lines[i]);
          rows.push(head.map((_, c) => row[c] || ""));
          i++;
        }
        out.push({ type: "table", head, align: head.map((_, c) => align[c] || "left"), rows });
        continue;
      }
      if ((m = RE.item.exec(line))) {
        const base = m[1].length;
        const ordered = /\d/.test(m[2]);
        const list = { type: "list", ordered, start: ordered ? parseInt(m[2], 10) : 1, items: [] };
        while (i < lines.length) {
          m = RE.item.exec(lines[i]);
          if (!m || m[1].length > base + 1 || m[1].length < base || /\d/.test(m[2]) !== ordered || RE.rule.test(lines[i])) break;
          const inner = m[1].length + m[2].length + 1;
          const body = [m[4]];
          i++;
          while (i < lines.length) {
            const l = lines[i];
            const ind = l.length - l.trimStart().length;
            if (!l.trim()) {
              let n = i + 1;
              while (n < lines.length && !lines[n].trim()) n++;
              if (n >= lines.length) { i = n; break; }
              const nextInd = lines[n].length - lines[n].trimStart().length;
              if (nextInd > base + 1) { body.push(""); i++; continue; }
              i = n; break;
            }
            if (ind > base + 1) { body.push(l.slice(Math.min(ind, inner))); i++; continue; }
            if (startsBlock(lines, i) || body[body.length - 1] === "") break;
            body.push(l.trim()); i++; // lazy continuation
          }
          const task = /^\[([ xX])\]\s+/.exec(body[0]);
          if (task) body[0] = body[0].slice(task[0].length);
          list.items.push({ checked: task ? task[1] !== " " : null, blocks: parseLines(body) });
        }
        out.push(list);
        continue;
      }
      const para = [line];
      i++;
      while (i < lines.length && lines[i].trim() && !startsBlock(lines, i)) { para.push(lines[i]); i++; }
      out.push({ type: "paragraph", text: para.map((l) => l.trimStart()).join("\n").trimEnd() });
    }
    return out;
  }

  // ---- Inline ----
  const SAFE_URL = /^(https?:\/\/|mailto:)/i;
  const INLINE = [
    [/^\\([!-\/:-@\[-`{-~])/, (m) => ({ type: "text", text: m[1] })],
    [/^(`+)([\s\S]*?[^`])\1(?!`)/, (m) => ({ type: "code", text: m[2].replace(/^ (.*[^ ].*) $/, "$1") })],
    [/^(\*\*|__)(?=\S)([\s\S]*?\S)\1(?![*_])/, (m) => ({ type: "strong", children: inline(m[2]) })],
    [/^~~(?=\S)([\s\S]*?\S)~~/, (m) => ({ type: "strike", children: inline(m[1]) })],
    [/^\*(?=[^\s*])((?:\*\*[\s\S]*?\*\*|[^*])*?[^\s*]|\S)\*(?!\*)/, (m) => ({ type: "em", children: inline(m[1]) })],
    [/^_(?=[^\s_])([^_]*[^\s_])_(?![A-Za-z0-9_])/, (m, prev) => /\w/.test(prev) ? null : ({ type: "em", children: inline(m[1]) })],
    // Images become links: loading one would contact an outside server.
    [/^!?\[((?:[^\[\]]|\[[^\]]*\])*)\]\(\s*<?((?:[^\s()<>]|\([^\s()]*\))+)>?(?:\s+["'][^)]*["'])?\s*\)/,
      (m) => SAFE_URL.test(m[2]) ? { type: "link", url: m[2], children: inline(m[1] || m[2]) } : { type: "text", text: m[1] }],
    [/^<(https?:\/\/[^\s>]+)>/i, (m) => ({ type: "link", url: m[1], children: [{ type: "text", text: m[1] }] })],
    [/^https?:\/\/[^\s<>]*[^\s<>.,:;"')\]*_]/i, (m, prev) => /\w/.test(prev) ? null : ({ type: "link", url: m[0], children: [{ type: "text", text: m[0] }] })],
    [/^(?: {2,})?\n/, () => ({ type: "break" })],
    [/^<br\s*\/?>/i, () => ({ type: "break" })],
  ];

  function inline(text) {
    const out = [];
    let i = 0, plain = "";
    const flush = () => { if (plain) { out.push({ type: "text", text: plain }); plain = ""; } };
    while (i < text.length) {
      if (/[\\`*_~!\[<h \n]/i.test(text[i])) {
        const rest = text.slice(i);
        let hit = null, len = 0;
        for (const [re, make] of INLINE) {
          const m = re.exec(rest);
          if (m && (hit = make(m, text[i - 1] || " "))) { len = m[0].length; break; }
        }
        if (hit) {
          if (hit.type === "text") plain += hit.text; else { flush(); out.push(hit); }
          i += len; continue;
        }
      }
      plain += text[i++];
    }
    flush();
    return out;
  }

  // ---- Code colors ----
  const WORDS = new Set(("and as async await break case catch class const continue def default defer del do elif else enum except export extends extension false False final finally fn for foreach from func function global guard if impl import in init interface is lambda let match mod mut namespace new nil None not null of or override package pass private protocol public pub raise return self some static struct super switch this throw throws trait true True try type typeof union use using var void where while with yield " +
    "echo fi then done esac select SELECT FROM WHERE INSERT INTO UPDATE DELETE CREATE TABLE JOIN LEFT ON GROUP BY ORDER LIMIT AND OR NOT NULL AS SET VALUES").split(" "));
  const HASH = /^(py|python|sh|bash|zsh|shell|yaml|yml|ruby|rb|toml|ini|r|perl|make|makefile|dockerfile|powershell|ps1|conf)$/i;
  const PLAIN = /^(text|txt|plain|plaintext|markdown|md|)$/i;

  function highlight(code, lang) {
    if (PLAIN.test(lang) || code.length > 40000) return [["", code]];
    const comment = HASH.test(lang) ? "#[^\\n]*" : /^sql|lua|haskell$/i.test(lang) ? "--[^\\n]*"
      : /^(html|xml|svg)$/i.test(lang) ? "<!--[\\s\\S]*?-->" : "\\/\\/[^\\n]*|\\/\\*[\\s\\S]*?(?:\\*\\/|$)";
    const re = new RegExp(`(${comment})|("""[\\s\\S]*?(?:"""|$)|"(?:\\\\.|[^"\\\\\\n])*"?|'(?:\\\\.|[^'\\\\\\n])*'?|\`(?:\\\\.|[^\`\\\\])*\`?)|(\\b\\d[\\w.]*\\b)|([A-Za-z_$][\\w$]*)(?=(\\s*\\()?)`, "g");
    const out = [];
    let last = 0, m;
    while ((m = re.exec(code))) {
      const kind = m[1] ? "comment" : m[2] ? "string" : m[3] ? "number" : WORDS.has(m[4]) ? "keyword" : m[5] ? "call" : "";
      if (!kind) continue;
      if (m.index > last) out.push(["", code.slice(last, m.index)]);
      out.push([kind, m[0]]);
      last = m.index + m[0].length;
    }
    if (last < code.length) out.push(["", code.slice(last)]);
    return out;
  }

  // ---- DOM ----
  const el = (tag, cls) => { const n = document.createElement(tag); if (cls) n.className = cls; return n; };

  function addInline(node, tokens) {
    for (const t of tokens) {
      if (t.type === "text") node.append(t.text);
      else if (t.type === "break") node.append(el("br"));
      else if (t.type === "code") { const c = el("code"); c.textContent = t.text; node.append(c); }
      else if (t.type === "link") {
        const a = el("a");
        a.href = t.url; a.target = "_blank"; a.rel = "noopener noreferrer";
        addInline(a, t.children); node.append(a);
      } else {
        const n = el({ strong: "strong", em: "em", strike: "del" }[t.type]);
        addInline(n, t.children); node.append(n);
      }
    }
    return node;
  }

  function renderBlock(b) {
    switch (b.type) {
      case "heading": return addInline(el("h" + Math.min(b.level + 1, 6)), inline(b.text));
      case "rule": return el("hr");
      case "quote": { const q = el("blockquote"); b.blocks.forEach((c) => q.append(renderBlock(c))); return q; }
      case "code": {
        const box = el("div", "code"), bar = el("div", "code-bar"), name = el("span"), copy = el("button", "text-btn");
        name.textContent = b.lang || "code";
        copy.type = "button"; copy.dataset.copyCode = ""; copy.textContent = "Copy";
        bar.append(name, copy);
        const pre = el("pre"), code = el("code");
        pre.tabIndex = 0;
        for (const [kind, text] of highlight(b.text, b.lang)) {
          if (!kind) { code.append(text); continue; }
          const s = el("span", "tok-" + kind); s.textContent = text; code.append(s);
        }
        pre.append(code); box.append(bar, pre);
        return box;
      }
      case "table": {
        const wrap = el("div", "table"), table = el("table"), thead = el("thead"), tbody = el("tbody");
        wrap.tabIndex = 0;
        const row = (cells, tag) => {
          const tr = el("tr");
          cells.forEach((c, i) => { const td = addInline(el(tag), inline(c)); td.style.textAlign = b.align[i]; tr.append(td); });
          return tr;
        };
        thead.append(row(b.head, "th"));
        b.rows.forEach((r) => tbody.append(row(r, "td")));
        table.append(thead, tbody); wrap.append(table);
        return wrap;
      }
      case "list": {
        const list = el(b.ordered ? "ol" : "ul");
        if (b.ordered && b.start !== 1) list.start = b.start;
        for (const item of b.items) {
          const li = el("li");
          if (item.checked !== null) {
            li.className = "task" + (item.checked ? " checked" : "");
            li.append(el("span", "tick"));
          }
          item.blocks.forEach((c) => {
            if (c.type === "paragraph") addInline(li.appendChild(el("p")), inline(c.text));
            else li.append(renderBlock(c));
          });
          list.append(li);
        }
        return list;
      }
      default: return addInline(el("p"), inline(b.text));
    }
  }

  // Updates only the blocks that changed, so text you already see (or have
  // selected) stays put while the rest streams in.
  function render(node, text) {
    const blocks = parse(text);
    const keys = node._keys || [];
    const next = blocks.map((b) => JSON.stringify(b));
    next.forEach((key, i) => {
      if (keys[i] === key) return;
      const fresh = renderBlock(blocks[i]);
      if (node.children[i]) node.children[i].replaceWith(fresh); else { fresh.classList.add("fresh"); node.append(fresh); }
    });
    while (node.children.length > next.length) node.lastElementChild.remove();
    node._keys = next;
  }

  const api = { parse, inline, highlight, render };
  if (typeof module !== "undefined") module.exports = api; else root.Markdown = api;
})(this);
