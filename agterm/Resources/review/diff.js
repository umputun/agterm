// A patch with all its files in one scroll. The app names the place of each row, so a card sits where it does on a Mac.
formats.diff = () => {
  const sheet = document.getElementById('sheet');
  const text = content.text.split('\n');
  if (text.at(-1) === '') text.pop();
  const rows = text.map((line) => ({cls: /^(@@|\\)/.test(line) ? 'hunk' : 'head', number: '', html: escapeHTML(line)}));
  let largest = 0;
  for (const file of content.files) {
    const lines = [];
    for (let i = 0; i < file.lines.length; i += 3) lines.push({row: file.lines[i], old: file.lines[i + 1], new: file.lines[i + 2]});
    // each side is highlighted whole, so a comment opened on an earlier line keeps its color
    const side = (skip) => highlightLines(lines.filter((l) => l[skip]).map((l) => text[l.row].slice(1)).join('\n'), file.language);
    const old = side('old'), now = side('new');
    let o = 0, n = 0;
    for (const line of lines) {
      const html = line.new ? now[n] : old[o];
      if (line.old) o++;
      if (line.new) n++;
      const number = line.new || line.old;
      largest = Math.max(largest, number);
      rows[line.row] = {cls: line.old && line.new ? 'same' : line.new ? 'added' : 'removed', number, html, id: `${file.path}\n${line.old}\n${line.new}`};
    }
  }
  // a file with no lines, such as a binary one, takes its note on its header
  for (const file of content.files) if (!file.lines.length) rows[file.row].cls = 'head file';
  document.documentElement.style.setProperty('--digits', String(largest).length);
  sheet.innerHTML = chunked(rows.map((row, i) => `<div class="row ${row.cls}" data-row="${i}"><span class="num">${row.number}</span><span class="code">${row.html || ' '}</span></div>`), 'chunk');
  const drawnRows = Array.from(sheet.querySelectorAll('.row'));
  const selector = '.row:is(.same, .added, .removed, .file)';
  if (!sheet.wired) {
    writeOnClick(sheet, selector);
    sheet.wired = true;
  }
  document.querySelector('.top')?.remove();
  const base = flow(sheet, selector);
  const topRow = () => drawnRows.findIndex((el) => base.isShown(el));
  const rowOf = (el) => Number((isItem(el) ? base.lineOfItem(el) : el)?.dataset.row ?? topRow());
  const fileAt = (row) => content.files.findLastIndex((file) => file.row <= row);
  base.lineOfItem = (el) => view.lineOf(drawn.get(el.dataset.key)?.item);
  return Object.assign(base, {
    lineOf: (item) => (item?.row == null ? null : drawnRows[item.row]) || null,
    isExact: (item) => item.exact,
    target: (el) => ({row: Number(el.dataset.row)}),
    fileTarget: () => ({file: true, row: stop?.el && base.isShown(stop.el) ? rowOf(stop.el) : Math.max(0, topRow())}),
    parts: () => content.files.map((file) => ({el: drawnRows[file.row], line: drawnRows[file.row], text: file.path, label: ''})),
    currentPart: () => fileAt(Math.max(0, topRow())),
    goPart: (part) => {
      const row = Number(part.el.dataset.row);
      setStop({el: drawnRows.slice(row).find((el) => el.matches(selector))}, false);
      part.el.scrollIntoView({block: 'start', behavior: 'instant'});
    },
    // the line at the top, and how far below the top it is
    place: () => {
      const shown = drawnRows.slice(Math.max(0, topRow())).slice(0, 200).filter((el) => rows[el.dataset.row].id && base.isShown(el));
      return shown.map((el) => ({id: rows[el.dataset.row].id, top: el.getBoundingClientRect().top}));
    },
    restore: (places) => {
      const byID = new Map(rows.map((row, i) => [row.id, i]));
      const kept = places.find((place) => byID.has(place.id));
      if (kept) scrollBy({top: drawnRows[byID.get(kept.id)].getBoundingClientRect().top - kept.top, behavior: 'instant'});
    },
  });
};
