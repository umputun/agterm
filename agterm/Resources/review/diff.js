// A patch one file at a time, as on a Mac. The app names the place of each line, so a card sits where it does there.
formats.diff = () => {
  const sheet = document.getElementById('sheet');
  const text = content.text.split('\n');
  const files = content.files;
  const lineEls = [];
  let current = 0;
  const sections = files.map((file) => {
    const el = make('file', '', 'section');
    const title = el.appendChild(make('path'));
    title.append(make('status s-' + file.status, file.status, 'span'), make('', file.path, 'span'));
    const facts = file.facts.join(', ') || (file.numbers.length ? '' : 'no content changes');
    if (facts) title.append(make('facts', facts, 'span'));
    el.append(make('top'), make('lines'));
    el.hidden = true;
    return el;
  });
  const fill = (index) => {
    const file = files[index], lines = [];
    for (let i = 0; i < file.numbers.length; i += 2) lines.push({row: file.row + i / 2, old: file.numbers[i], new: file.numbers[i + 1]});
    // each side is highlighted whole, so a comment opened on an earlier line keeps its color
    const side = (name) => highlightLines(lines.filter((l) => l[name]).map((l) => text[l.row]).join('\n'), file.language);
    const old = side('old'), now = side('new');
    const words = new Map(), gaps = new Map();
    for (let i = 0; i < file.words.length; i += 3) words.set(file.words[i], [...(words.get(file.words[i]) || []), [file.words[i + 1], file.words[i + 2]]]);
    for (let i = 0; i < file.gaps.length; i += 2) gaps.set(file.gaps[i], file.gaps[i + 1]);
    const gap = (after) => {
      const count = gaps.get(after);
      return count ? [`<div class="gap">⋯ ${count} unchanged line${count === 1 ? '' : 's'}</div>`] : [];
    };
    let o = 0, n = 0;
    const rows = lines.flatMap((line) => {
      const html = markWords(line.new ? now[n] : old[o], words.get(line.row));
      if (line.old) o++;
      if (line.new) n++;
      const [cls, mark] = line.old && line.new ? ['same', ''] : line.new ? ['added', '+'] : ['removed', '-'];
      return [`<div class="row ${cls}" data-row="${line.row}"><span class="num">${line.new || line.old}</span><span class="mark">${mark}</span><span class="code">${html || ' '}</span></div>`, ...gap(line.row)];
    });
    sections[index].style.setProperty('--digits', String(file.numbers.reduce((most, n) => Math.max(most, n), 0)).length);
    sections[index].lastChild.innerHTML = chunked([...gap(-1), ...rows], 'chunk');
    for (const el of sections[index].querySelectorAll('.row')) lineEls[el.dataset.row] = el;
  };
  // the lines of a file are drawn when it is first opened, and its cards stay above them until then
  const open = (index) => {
    current = index;
    sections.forEach((el, i) => { el.hidden = i !== index; });
    if (!sections[index].lastChild.firstChild && files[index].numbers.length) fill(index);
    view?.put(state.items.map((item) => drawn.get(item.key)).filter(Boolean));
  };
  sheet.replaceChildren(...sections);
  if (!sheet.wired) {
    writeOnClick(sheet, '.row');
    sheet.addEventListener('click', (ev) => { if (ev.target.closest('.gap')) send('whole'); });
    sheet.wired = true;
  }
  // git prints a path that changed its type twice, and a note on the whole of it goes with the one that is open
  const sectionOf = (item) => (!item.lines && files[item.file].path === files[current].path ? current : item.file);
  const base = flow(sheet, '.row', {topOf: (item) => sections[sectionOf(item)].querySelector('.top'), part: () => sections[current]});
  const toTop = () => scrollTo({top: 0, behavior: 'instant'});
  const idOf = (el) => {
    const at = 2 * (el.dataset.row - files[current].row);
    return files[current].numbers.slice(at, at + 2).join();
  };
  const made = Object.assign(base, {
    lineOf: (item) => (item?.row == null ? null : lineEls[item.row]) || null,
    isExact: (item) => item.exact,
    // the mark of a changed line stands for all the lines changed with it
    target: (el, ev) => ({row: Number(el.dataset.row), ...(ev?.target.closest('.mark')?.textContent && {change: true})}),
    fileTarget: () => ({file: current}),
    holds: (el) => sections[current].contains(el),
    uncover(el) {
      const index = sections.findIndex((section) => section.contains(el));
      if (index >= 0 && index !== current) open(index);
    },
    parts: () => files.map((file, index) => ({index, text: file.path, label: file.status, count: state.items.filter((item) => item.kind === 'note' && item.file === index).length})),
    currentPart: () => current,
    goPart: ({index}) => {
      const act = () => {
        open(index);
        setStop(null);
        toTop();
      };
      if (index === current) act(); else leaveEditor(act);
    },
    // the lines on screen, and how far below the top each is
    place: () => ({file: current, lines: base.lines().filter(base.isShown).map((el) => ({id: idOf(el), top: el.getBoundingClientRect().top}))}),
    restore: ({file, lines}) => {
      open(file);
      const now = new Map(base.lines().map((el) => [idOf(el), el]));
      const kept = lines.find((line) => now.has(line.id));
      if (kept) scrollBy({top: now.get(kept.id).getBoundingClientRect().top - kept.top, behavior: 'instant'});
    },
  });
  open(0);
  return made;
};
