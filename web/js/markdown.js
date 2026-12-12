/* Minimal, safe Markdown renderer for Copilot answers.

   Everything is HTML-escaped first; only a small whitelist of constructs is
   turned back into markup. No raw HTML from the model ever reaches the DOM. */

import { escapeHtml } from "./format.js";

function inline(text) {
  return text
    .replace(/`([^`\n]+)`/g, "<code>$1</code>")
    .replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>")
    .replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<em>$2</em>")
    .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g,
      '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>');
}

function blocks(source) {
  const out = [];
  let list = null;
  let paragraph = [];
  let rows = null;

  const flushParagraph = () => {
    if (paragraph.length) {
      out.push(`<p>${paragraph.join("<br>")}</p>`);
      paragraph = [];
    }
  };
  const closeList = () => {
    if (list) {
      out.push(`</${list}>`);
      list = null;
    }
  };

  for (const raw of source.split("\n")) {
    const line = raw.trim();
    if (!line) {
      flushParagraph();
      closeList();
      continue;
    }
    const heading = /^<h3>(.*?)<\/h3>$/.exec(line);
    if (heading) {
      flushParagraph();
      closeList();
      out.push(`<h3>${heading[1]}</h3>`);
      continue;
    }
    if (/^<hr\s*\/?>$/.test(line)) {
      flushParagraph();
      closeList();
      out.push("<hr>");
      continue;
    }
    if (line.startsWith("|") && line.endsWith("|")) {
      flushParagraph();
      closeList();
      rows = rows || [];
      rows.push(line.slice(1, -1).split("|").map((cell) => cell.trim()));
      continue;
    }
    if (rows) {
      out.push(tableHtml(rows));
      rows = null;
    }
    const ordered = /^\d+[.)]\s+/.exec(line);
    const bullet = /^[-*]\s+/.exec(line);
    if (ordered || bullet) {
      flushParagraph();
      const kind = ordered ? "ol" : "ul";
      if (list !== kind) {
        closeList();
        out.push(`<${kind}>`);
        list = kind;
      }
      out.push(`<li>${line.replace(/^(\d+[.)]|[-*])\s+/, "")}</li>`);
      continue;
    }
    if (line.startsWith("&gt; ")) {
      flushParagraph();
      closeList();
      out.push(`<blockquote>${line.slice(5)}</blockquote>`);
      continue;
    }
    closeList();
    paragraph.push(line);
  }
  if (rows) out.push(tableHtml(rows));
  flushParagraph();
  closeList();
  return out.join("");
}

function tableHtml(rows) {
  const clean = rows.filter((row) => !row.every((cell) => /^:?-{2,}:?$/.test(cell) || cell === ""));
  if (!clean.length) return "";
  const [header, ...body] = clean;
  return `<table class="md-table">
    <thead><tr>${header.map((cell) => `<th>${cell}</th>`).join("")}</tr></thead>
    <tbody>${body.map((row) => `<tr>${row.map((cell) => `<td>${cell}</td>`).join("")}</tr>`).join("")}</tbody>
  </table>`;
}

export function renderMarkdown(text) {
  if (!text) return "";
  const codeBlocks = [];
  let source = String(text).replace(/```([\w+-]*)\r?\n?([\s\S]*?)```/g, (_, lang, code) => {
    codeBlocks.push({ lang, code });
    return `\u0000CODE${codeBlocks.length - 1}\u0000`;
  });

  source = escapeHtml(source);
  source = source.replace(/^#{1,4}\s+(.+)$/gm, "<h3>$1</h3>");
  source = source.replace(/^---+\s*$/gm, "<hr>");
  source = inline(source);

  let html = blocks(source);

  for (let index = 0; index < codeBlocks.length; index += 1) {
    const { lang, code } = codeBlocks[index];
    const label = lang ? `<span class="code-lang">${escapeHtml(lang)}</span>` : "";
    const body = `<pre>${label}<code>${escapeHtml(code.replace(/\n$/, ""))}</code></pre>`;
    html = html.replaceAll(`\u0000CODE${index}\u0000`, body);
  }
  // A placeholder alone on its line ends up inside a paragraph; unwrap it.
  html = html.replace(/<p>\s*(<pre>[\s\S]*?<\/pre>)\s*<\/p>/g, "$1");
  return html;
}
