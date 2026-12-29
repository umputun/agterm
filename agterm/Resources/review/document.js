// A text file row by row, and rendered markdown, whose blocks know the source lines they came from.
const chunked = (rows, cls) => {
  const size = 400, parts = [];
  for (let i = 0; i < rows.length; i += size) parts.push(`<section class="${cls}">${rows.slice(i, i + size).join('')}</section>`);
  return parts.join('');
};

formats.text = () => {
  const sheet = document.getElementById('sheet');
  const html = highlightLines(content.text, content.language);
  document.documentElement.style.setProperty('--digits', String(html.length).length);
  sheet.innerHTML = chunked(html.map((line, i) => `<div class="row" data-ls="${i + 1}"><span class="num">${i + 1}</span><span class="code">${line || ' '}</span></div>`), 'chunk');
  const rows = Array.from(sheet.querySelectorAll('.row'));
  writeOnClick(sheet, '.row');
  return Object.assign(flow(sheet, '.row'), {
    lineOf: (item) => (item?.lines ? rows[item.lines[1] - 1] : null) || null,
    isExact: (item) => !!item.lines && item.lines[0] === item.lines[1],
    target: (row) => ({lines: [Number(row.dataset.ls), Number(row.dataset.ls)]}),
    fileTarget: () => ({file: 0}),
  });
};

// the cards on a file another viewer shows, which take the room they need above it
formats.cards = () => {
  const made = Object.assign(flow(document.getElementById('sheet'), '.row'), {
    lineOf: () => null,
    fileTarget: () => ({file: 0}),
    height: () => bar.offsetHeight + top.offsetHeight,
  });
  const top = document.querySelector('body > .top');
  new ResizeObserver(() => { if (view === made) tellShown(); }).observe(top);
  return made;
};

formats.markdown = () => {
  const sheet = document.getElementById('sheet');
  const lines = content.text.split('\n');
  const isBlank = (n) => !(lines[n - 1] || '').trim();
  const at = (first, last) => `data-ls="${first}" data-le="${last}"`;
  const code = (text, first, language) => {
    const rows = highlightLines(text.replace(/\n$/, ''), language).map((line, i) => `<div class="cl"${isBlank(first + i) ? '' : ' ' + at(first + i, first + i)}>${line || ' '}</div>`);
    return `<pre class="code">${rows.join('')}</pre>`;
  };
  const md = markdown({}, content.images);
  // the front matter shows as code; blank lines in its place keep the parser's line numbers those of the file
  let front = '', body = content.text;
  const fm = /^---\n([\s\S]*?)\n---[ \t]*(?:\n|$)/.exec(body);
  if (fm) {
    front = code(fm[1], 2, 'yaml');
    body = '\n'.repeat(fm[0].split('\n').length - 1) + body.slice(fm[0].length);
  }
  const tokens = md.parse(body, {});
  for (const token of tokens) {
    if (token.map && ['paragraph_open', 'heading_open', 'tr_open', 'hr'].includes(token.type)) {
      let last = token.map[1];
      while (last > token.map[0] + 1 && isBlank(last)) last--;
      token.attrSet('data-ls', String(token.map[0] + 1));
      token.attrSet('data-le', String(last));
    }
    const first = token.type === 'inline' && token.children?.[0];
    const task = first?.type === 'text' && /^\[([ xX])\]\s/.exec(first.content);
    if (task) {
      first.content = first.content.slice(task[0].length);
      token.children.unshift(Object.assign(new md.core.State.prototype.Token('html_inline', '', 0),
                                           {content: `<span class="task${task[1] === ' ' ? '' : ' done'}"></span>`}));
    }
  }
  const rules = md.renderer.rules;
  rules.paragraph_open = (tk, i, opts, env, self) => (tk[i].hidden ? `<span class="tight"${self.renderAttrs(tk[i])}>` : self.renderToken(tk, i, opts));
  rules.paragraph_close = (tk, i, opts, env, self) => (tk[i].hidden ? '</span>' : self.renderToken(tk, i, opts));
  rules.fence = (tk, i) => code(tk[i].content, tk[i].map[0] + 2, tk[i].info.trim().split(/\s+/)[0]);
  rules.code_block = (tk, i) => code(tk[i].content, tk[i].map[0] + 1, '');
  sheet.innerHTML = front + md.renderer.render(tokens, md.options, {});
  const blocks = Array.from(sheet.querySelectorAll('[data-ls]'));
  const range = (el) => [Number(el.dataset.ls), Number(el.dataset.le)];
  writeOnClick(sheet, '[data-ls]');
  const lineOf = (item) => {
    if (!item?.lines) return null;
    const [first, last] = item.lines;
    const over = blocks.findLast((el) => range(el)[0] <= last && range(el)[1] >= first);
    if (over) return over;
    // a line that draws nothing, such as a fence or a table's separator, belongs to the block it touches
    const touches = (from, to) => { for (let n = from; n <= to; n++) if (isBlank(n)) return false; return true; };
    const before = blocks.findLast((el) => range(el)[1] < first);
    if (before && touches(range(before)[1] + 1, last)) return before;
    const after = blocks.find((el) => range(el)[0] > last);
    return after && touches(first, range(after)[0] - 1) ? after : null;
  };
  const headings = Array.from(sheet.querySelectorAll('h1, h2, h3, h4, h5, h6'));
  return Object.assign(flow(sheet, '[data-ls]'), {
    lineOf,
    isExact: (item) => {
      const el = lineOf(item);
      return !!el && range(el)[0] === item.lines[0] && range(el)[1] === item.lines[1];
    },
    target: (el) => ({lines: range(el)}),
    fileTarget: () => ({file: 0}),
    parts: () => headings.map((el) => ({el, line: el, text: el.textContent, label: ''})),
    currentPart: () => headings.findLastIndex((el) => el.getBoundingClientRect().top < 80),
  });
};
