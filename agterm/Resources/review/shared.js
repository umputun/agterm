// The page of a review. It draws what the app's review holds and tells the app what the user does; it decides nothing
// and keeps nothing. All scripts here run as one, in the app's own content world, since the document's JavaScript is off.
// Each format has its own part, which lays the reviewed text out and says where the cards go.
const send = (name, more = {}) => webkit.messageHandlers.agtermReview.postMessage({do: name, ...more});
const make = (cls, text = '', tag = 'div') => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text) el.textContent = text;
  if (tag === 'button') el.type = 'button';
  return el;
};
const escapeHTML = (s) => s.replace(/[&<>"']/g, (c) => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
const touch = matchMedia('(pointer: coarse)').matches;
// how far the visible part is down the view. While the keyboard rises iOS reports a shift that part has no room for,
// and may keep it until the next scroll
const visibleShift = () => Math.max(0, Math.min(visualViewport.offsetTop, innerHeight - visualViewport.height));
const formats = {};

let content = null;
let view = null;
let state = {items: [], bar: {}, pause: null, flushes: 0};
// what the keys act on: a line's element, or a card's or note's with the choice in it
let stop = null;
// the number of the flush that took the text of the editor; typing waits until the app is done with it
let frozen = 0;
// the text of an editor the page is about to draw anew, which the app may not have heard to the end yet
let kept = null;
// parted is the file of a folder last taken off the page, with its place, which its changes give back
let parted = null;
// returning is the place a file comes back to once its cards are drawn, which move its lines
let returning = null;
const drawn = new Map();
const itemEls = new WeakSet();
// a reviewed page's elements reach here too, and one can name a field of its form after any property read off it
const isItem = (el) => itemEls.has(el);

// highlight spans can cross lines, and each row has to be valid html of its own
const highlightLines = (text, language) => {
  if (!language || !hljs.getLanguage(language)) return text.split('\n').map(escapeHTML);
  let html;
  try { html = hljs.highlight(text, {language, ignoreIllegals: true}).value; } catch (_) { return text.split('\n').map(escapeHTML); }
  const lines = [], open = [];
  let line = '';
  for (const m of html.matchAll(/<span class="([^"]*)">|<\/span>|\n|[^<\n]+/g)) {
    if (m[0] === '\n') {
      lines.push(line + '</span>'.repeat(open.length));
      line = open.map((c) => `<span class="${c}">`).join('');
      continue;
    }
    if (m[0] === '</span>') open.pop();
    if (m[1] !== undefined) open.push(m[1]);
    line += m[0];
  }
  lines.push(line + '</span>'.repeat(open.length));
  return lines;
};

// ranges are offsets in the line's text, which its html wraps in tags and writes some characters of as an entity
const markWords = (html, ranges) => {
  if (!ranges) return html;
  let at = 0;
  return html.replace(/<[^>]*>|&[a-z#0-9]+;|[^<&]/gi, (piece) => {
    if (piece[0] === '<') return piece;
    const inside = ranges.some(([from, to]) => at >= from && at < to);
    at++;
    return inside ? `<b class="word">${piece}</b>` : piece;
  }).replaceAll('</b><b class="word">', '');
};

const decoded = (text) => { try { return decodeURIComponent(text); } catch (_) { return text; } };
// raw html shows as text, a picture only when the app sent it with the review, and a link only when it leaves for the web
const markdown = (options, pictures) => {
  const md = markdownit({html: false, linkify: true, ...options});
  const isWeb = (url) => /^https?:\/\//i.test(url);
  md.renderer.rules.image = (tokens, i, opts, env, self) => {
    const key = decoded(tokens[i].attrGet('src') || '');
    const alt = escapeHTML(self.renderInlineAsText(tokens[i].children || [], opts, env));
    return Object.hasOwn(pictures, key) ? `<img src="${escapeHTML(pictures[key])}" alt="${alt}">` : `<span class="agterm-alt">${alt || escapeHTML(key)}</span>`;
  };
  md.renderer.rules.link_open = (tokens, i, opts, env, self) => {
    if (!isWeb(tokens[i].attrGet('href') || '')) tokens[i].attrs = [];
    return self.renderToken(tokens, i, opts);
  };
  return md;
};
let cardText = null;

// MARK: cards and notes

// a link to a picture shows it, as an image does; one quoted as code stays, as in ReviewCard.links
const showPictures = (text) => text.replace(/(`+)[\s\S]*?\1(?!`)|^ {0,3}~~~[\s\S]*?^ {0,3}~~~|!?\[[^\[\]]*\]\(<?([^)>\s]+)>?(?:\s+"[^"]*")?\)/gm,
  (all, tick, url) => (url && !all.startsWith('!') && Object.hasOwn(content.pictures, decoded(url)) ? '!' + all : all));
const optionHTML = (option) => {
  const words = [`<span class="label">${cardText.renderInline(showPictures(option.label))}</span>`];
  if (option.recommended) words.push('<span class="recommended">recommended</span>');
  if (option.description) words.push(`<span class="description">${cardText.renderInline(showPictures(option.description))}</span>`);
  return words.join(' ');
};

const buildItem = (item) => {
  const card = item.card && content.cards[item.card];
  const el = make('item k-' + item.kind);
  el.dataset.key = item.key;
  itemEls.add(el);
  const d = {el, place: el.appendChild(make('place')), choices: [], editor: null};
  if (card) {
    const text = el.appendChild(make('text'));
    text.innerHTML = cardText.render(showPictures(card.text));
    if (!text.textContent.trim() && !text.querySelector('img')) text.textContent = card.text;
    const choice = (html, cls) => {
      const box = make('choice ' + cls);
      box.setAttribute('role', card.multi ? 'checkbox' : 'radio');
      box.append(make('mark'), make('words'));
      box.lastChild.innerHTML = html;
      el.appendChild(box);
      d.choices.push(box);
    };
    for (const option of card.options) choice(optionHTML(option), card.multi ? 'many' : 'one');
    if (card.multi && card.options.length) {
      choice('<span class="description">none of these</span>', 'many');
      d.all = el.appendChild(make('choice all', 'select all', 'button'));
      d.choices.push(d.all);
    }
  }
  d.mine = el.appendChild(make('mine'));
  el.addEventListener('click', (ev) => {
    if (ev.target.closest('a, .editor')) return;
    const choice = ev.target.closest('.choice');
    if (choice) {
      setStop({el, choice: d.choices.indexOf(choice)}, false);
      return send('choose', {card: item.card, index: d.choices.indexOf(choice)});
    }
    if (String(getSelection())) return;
    setStop({el}, false);
    write({key: item.key});
  });
  return d;
};

const updateItem = (d, item) => {
  d.item = item;
  d.place.textContent = view.isExact(item) ? '' : item.place || '';
  d.el.classList.toggle('missing', item.missing);
  const card = item.card && content.cards[item.card];
  if (card) {
    const picked = card.options.map((_, i) => item.picks.includes(i)).concat(card.multi ? [item.none] : []);
    picked.forEach((on, i) => {
      d.choices[i].classList.toggle('on', on);
      d.choices[i].setAttribute('aria-checked', on);
    });
    if (d.all) d.all.textContent = item.picks.length === card.options.length ? 'unselect all' : 'select all';
  }
  d.mine.textContent = item.editing ? '' : item.text;
  if (d.editor && d.editor.id !== item.editing?.id) {
    d.editor.el.remove();
    d.editor = null;
  }
  if (item.editing && !d.editor) openEditor(d, item);
  if (d.editor) d.editor.remove.hidden = item.editing.isNew;
};

// MARK: the editor

const fit = (area) => {
  area.style.height = 'auto';
  area.style.height = area.scrollHeight + 2 + 'px';
};
// iOS shows its keyboard only for a focus made by the tap itself, and the editor comes with the app's answer to it, so
// the tap focuses this field and the editor takes the keyboard over
const keeper = make('keeper', '', 'textarea');
const write = (target) => {
  if (state.pause) return;
  // an open list would take the keys typed into the note
  closeList();
  if (touch && !document.activeElement?.closest('.editor')) {
    document.body.append(keeper);
    keeper.focus({preventScroll: true});
  }
  send('write', target);
};

const openEditor = (d, item) => {
  const id = item.editing.id;
  const el = d.el.appendChild(make('editor'));
  const area = el.appendChild(make('', '', 'textarea'));
  area.value = kept?.id === id ? kept.text : item.editing.text;
  kept = null;
  area.placeholder = item.hint;
  const row = el.appendChild(make('buttons'));
  const button = (title, act, cls = '') => {
    const b = row.appendChild(make(cls, title, 'button'));
    b.addEventListener('click', act);
    return b;
  };
  const save = () => send('save', {editor: id, text: area.value});
  const cancel = () => send('cancelEdit', {editor: id});
  button('Save', save, 'primary');
  button('Cancel', cancel);
  const remove = button('Delete', () => send('delete', {editor: id}), 'danger');
  row.append(make('hint', '⌘↵ save · esc cancel', 'span'));
  area.addEventListener('input', () => {
    send('typed', {editor: id, text: area.value});
    fit(area);
    view.relayout();
    view.revealEditor(el, true);
  });
  area.addEventListener('keydown', (ev) => {
    if (ev.isComposing || ev.key !== 'Escape') return;
    cancel();
    ev.preventDefault();
    ev.stopPropagation();
  });
  d.editor = {id, el, area, remove, isNew: true};
};
const editor = () => Array.from(drawn.values()).find((d) => d.editor);
// leaving is what waits for the app to save and close the open editor; other states can still come before that answer
let leaving = null;
let leaves = 0;
const leaveEditor = (next) => {
  const open = editor();
  if (!open) return next();
  leaving = next;
  send('save', {editor: open.editor.id, text: open.editor.area.value, leave: ++leaves});
};
const finishLeaving = () => {
  if (!leaving || state.leave !== leaves) return;
  const next = leaving, open = editor();
  leaving = null;
  // text the app could not save stays in view
  if (open) open.editor.area.focus(); else next();
};

const focusNewEditor = () => {
  const d = editor();
  if (!d?.editor.isNew) return;
  const {area, el} = d.editor;
  d.editor.isNew = false;
  view.uncover(d.el);
  fit(area);
  area.focus({preventScroll: true});
  area.setSelectionRange(area.value.length, area.value.length);
  setStop({el: d.el}, false);
  view.relayout();
  view.revealEditor(el);
};

// MARK: drawing

const draw = () => {
  const keys = new Set(state.items.map((item) => item.key));
  for (const [key, d] of drawn) {
    if (keys.has(key)) continue;
    // a note left empty is gone, and its line is current again
    if (stop?.el === d.el) stop = {el: view.lineOf(d.item)};
    view.remove(d);
    drawn.delete(key);
  }
  const here = state.items.filter((item) => !item.elsewhere);
  for (const item of here) {
    let d = drawn.get(item.key);
    if (!d) drawn.set(item.key, d = buildItem(item));
    updateItem(d, item);
  }
  view.put(here.map((item) => drawn.get(item.key)));
  // a class, since older WebKit does not look at a :has() rule again when the editor comes or goes
  for (const el of document.querySelectorAll('.writing')) el.classList.remove('writing');
  const area = editor()?.editor.area;
  for (let el = area?.closest('.item'); el; el = el.parentElement.closest('.slot')) el.classList.add('writing');
  if (area) area.readOnly = !!state.pause || frozen > state.flushes;
  document.body.classList.toggle('paused', !!state.pause);
  drawStop();
  drawBar();
  view.relayout();
  focusNewEditor();
  if (document.activeElement === keeper) editor()?.editor.area.focus({preventScroll: true});
  keeper.remove();
  finishLeaving();
  if (listKind) listEl.refresh();
};

// MARK: the keys' place

const drawStop = () => {
  view.unmark();
  for (const el of document.querySelectorAll('.choice.at')) el.classList.remove('at');
  if (!stop?.el) return;
  view.mark(stop.el);
  if (stop.choice !== undefined) stop.el.querySelectorAll('.choice')[stop.choice]?.classList.add('at');
};
const setStop = (next, scroll = true) => {
  stop = next?.el ? next : null;
  if (stop && scroll) view.uncover(stop.el);
  drawStop();
  if (!stop || !scroll) return;
  const choice = stop.choice === undefined ? null : stop.el.querySelectorAll('.choice')[stop.choice];
  view.reveal(stop.el, choice);
};
// a card can show with the choice the keys are on scrolled away, folded or under another card
const isUncovered = (el) => {
  const r = el.getBoundingClientRect();
  return el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2));
};
const choicesIn = (el) => (isItem(el) ? el.querySelectorAll('.choice').length : 0);
const enter = (el, last) => {
  const count = choicesIn(el);
  return count ? {el, choice: last ? count - 1 : 0} : {el};
};
// the first or last line on screen of what is being read, one that nothing covers when there is one
const readLine = (find) => {
  let covered;
  return view.lines()[find]((el) => {
    if (!view.isShown(el) || !view.isRead(el)) return false;
    if (!view.isCovered(el)) return true;
    covered ??= el;
    return false;
  }) ?? covered;
};
const firstOnScreen = () => setStop({el: readLine('find') ?? view.lines().find((el) => view.isShown(el))}, false);
// a place scrolled out of sight gives way to the first line on screen
const settleStop = () => {
  if (stop?.el && view.isShown(stop.el)) return true;
  firstOnScreen();
  return false;
};
const step = (by) => {
  if (!settleStop()) return;
  const count = choicesIn(stop.el);
  if (stop.choice !== undefined && stop.choice + by >= 0 && stop.choice + by < count) return setStop({el: stop.el, choice: stop.choice + by});
  const stops = view.stops();
  let at = stops.indexOf(stop.el);
  if (at < 0) at = view.near(stops, stop.el, by);
  const next = stops[at + by];
  if (next) setStop(enter(next, by < 0));
};
// the current line follows the page, and goes to its end once there is nothing left to turn
const turn = (by) => {
  const moved = view.page(by);
  // the first or last line can be far from the edge of a rendered page
  setStop({el: readLine(by < 0 || (moved && Number.isFinite(by)) ? 'find' : 'findLast')}, false);
};
// from is where a step to the next of `all` starts: the current one, or the one before the current place
const from = (all, by) => {
  const at = all.indexOf(stop?.el);
  if (at >= 0) return at;
  const stops = view.order();
  const here = stops.indexOf(stop?.el);
  const after = all.findIndex((el) => stops.indexOf(el) > here);
  return (after < 0 ? all.length : after) - (by > 0 ? 1 : 0);
};
const items = () => Array.from(document.querySelectorAll('.item'));
// listed is every item in the order of the text, those of a folder's other files among them
const listed = () => (state.items.some((item) => item.elsewhere) ? state.items : items().map((el) => drawn.get(el.dataset.key).item));
const go = (el, then = () => {}) => {
  const {key} = el.dataset;
  const act = () => {
    const d = drawn.get(key);
    if (!d) return;
    showNotes(true);
    setStop(enter(d.el));
    then();
  };
  if (view.holds(el)) act(); else leaveEditor(act);
};
const stepCard = (by) => {
  const cards = items().filter((el) => !el.classList.contains('k-note'));
  if (cards.length) go(cards[(from(cards, by) + by + cards.length) % cards.length]);
};
const nextOpen = () => {
  const open = new Set(state.items.filter((item) => item.kind === 'question' && item.open).map((item) => item.key));
  const all = items();
  const start = all.indexOf(stop?.el) + 1;
  const next = [...all.slice(start), ...all.slice(0, start)].find((el) => open.has(el.dataset.key));
  if (next) go(next);
};
const stepNote = (by) => {
  const notes = items().filter((el) => el.classList.contains('k-note'));
  if (notes.length) go(notes[(from(notes, by) + by + notes.length) % notes.length]);
};
const showNotes = (on) => {
  if (document.body.classList.contains('notes-off') !== on) return;
  const held = view.lines().find((el) => view.isShown(el)), top = held?.getBoundingClientRect().top;
  document.body.classList.toggle('notes-off', !on);
  // the line at the top stays there as the cards above it come and go; in a rendered page they float and move nothing
  if (held?.ownerDocument === document) scrollBy({top: held.getBoundingClientRect().top - top, behavior: 'instant'});
  // a stop on a card would leave the keys on something out of sight
  if (!on && stop && isItem(stop.el)) setStop({el: view.lineOf(drawn.get(stop.el.dataset.key).item)}, false);
  view.relayout();
  drawBar();
  tellShown();
};
const toggleNotes = () => showNotes(document.body.classList.contains('notes-off'));
const tellShown = () => send('shown', {
  hidden: document.body.classList.contains('notes-off'), parts: view.parts().length, listing: listKind !== null, height: view.height?.() ?? bar?.offsetHeight ?? 0,
});

// MARK: lists

const listEl = make('list');
let listKind = null;
const closeList = () => {
  if (!listKind) return;
  listKind = null;
  listEl.remove();
  tellShown();
};
// firstLine is what a list says of a card, whose pictures a template never loads
const firstLine = (card) => {
  const text = make('', '', 'template');
  text.innerHTML = cardText.render(showPictures(card.text));
  return text.content.textContent.trim().split('\n')[0] || card.text;
};
const goTo = (item, writes) => {
  const d = drawn.get(item.key);
  if (!d) return send('go', {key: item.key, writes});
  go(d.el, () => { if (writes) write({key: item.key}); });
};
const rowsOf = (kind) => {
  if (kind === 'parts') return view.parts().map((part) => ({...part, key: part.el ?? part.index, go: () => view.goPart(part)}));
  const rank = (item) => (item.kind === 'question' ? (item.open ? 0 : 1) : item.kind === 'remark' ? 2 : 3);
  const found = listed().filter((item) => (item.kind === 'note') === (kind === 'notes'));
  if (kind === 'questions') found.sort((a, b) => rank(a) - rank(b));
  return found.map((item) => ({
    el: drawn.get(item.key)?.el,
    key: item.key,
    kind: item.kind,
    done: item.kind !== 'note' && !item.open,
    label: item.short,
    text: [item.path, kind === 'notes' ? item.text.replaceAll('\n', ' ') : firstLine(content.cards[item.card])].filter(Boolean).join('  '),
    // a touch screen would raise its keyboard over the choices
    go: () => goTo(item, kind === 'questions' && !touch),
  }));
};
const openList = (kind) => {
  if (listKind === kind) return closeList();
  let rows = rowsOf(kind);
  if (!rows.length) return;
  closeList();
  listKind = kind;
  let at = Math.max(0, kind === 'parts' ? view.currentPart() : rows.findIndex((row) => row.el && row.el === stop?.el));
  const filter = make('', '', 'input');
  const body = make('rows');
  let shown = [];
  const fill = () => {
    const want = filter.value.toLowerCase();
    const holds = (row) => `${row.label} ${row.text}`.toLowerCase().includes(want);
    const letters = (row) => {
      let from = 0;
      return Array.from(want.replace(/\s/g, '')).every((letter) => (from = row.text.toLowerCase().indexOf(letter, from) + 1) > 0);
    };
    shown = rows.filter(holds).concat(kind === 'parts' ? [] : rows.filter((row) => !holds(row) && letters(row)));
    body.replaceChildren(...shown.map((row, i) => {
      const el = make('entry' + (row.kind ? ' k-' + row.kind : '') + (row.done ? ' done' : '') + (i === at ? ' at' : ''));
      el.append(make('where', row.label || '', 'span'), make('what', row.text, 'span'), make('count', row.count ? String(row.count) : '', 'span'));
      el.addEventListener('click', () => pick(row));
      return el;
    }));
    body.children[at]?.scrollIntoView({block: 'nearest'});
  };
  listEl.refresh = () => {
    const held = shown[at]?.key;
    rows = rowsOf(kind);
    if (!rows.length) return closeList();
    fill();
    const now = shown.findIndex((row) => row.key === held);
    at = now < 0 ? Math.max(0, Math.min(at, shown.length - 1)) : now;
    fill();
  };
  const pick = (row) => {
    closeList();
    row?.go();
  };
  const move = (by) => {
    at = Math.max(0, Math.min(shown.length - 1, at + by));
    fill();
  };
  listEl.dataset.kind = kind;
  listEl.replaceChildren(filter, body);
  filter.placeholder = kind === 'questions' ? 'Filter the inbox' : kind === 'notes' ? 'Filter the notes' : 'Filter';
  filter.addEventListener('input', () => { at = 0; fill(); });
  listEl.keys = (ev) => {
    const typing = ev.target === filter;
    if (ev.key === 'ArrowDown' || (ev.ctrlKey && ev.key === 'n') || (!typing && ev.key === 'j')) move(1);
    else if (ev.key === 'ArrowUp' || (ev.ctrlKey && ev.key === 'p') || (!typing && ev.key === 'k')) move(-1);
    else if (ev.key === 'Enter') pick(shown[at]);
    else if (ev.key === 'Escape') closeList();
    else return typing;
    ev.preventDefault();
    return true;
  };
  document.body.append(listEl);
  fill();
  // on a touch screen the field would bring the keyboard up over the list
  if (!touch) filter.focus();
  tellShown();
};
document.addEventListener('pointerdown', (ev) => {
  if (listKind && !ev.target.closest('.list, .bar')) closeList();
}, true);

// MARK: the bar of a screen that has no strip of its own

const bar = make('bar');
const barButtons = {};
const buildBar = () => {
  const controls = make('controls');
  const add = (name, title, act, to = controls) => {
    const b = to.appendChild(make(name, '', 'button'));
    b.setAttribute('aria-label', title);
    b.addEventListener('click', act);
    barButtons[name] = b;
    if (['later', 'cancel', 'submit', 'again'].includes(name)) return;
    b.append(make('icon', '', 'span'), make('count', '', 'span'));
  };
  add('parts', content.format === 'diff' ? 'Files' : 'Contents', () => openList('parts'));
  add('questions', 'Inbox', () => openList('questions'));
  add('notes', 'Notes', () => openList('notes'));
  add('hide', '', toggleNotes);
  add('file', 'File note', () => write(view.fileTarget()));
  add('whole', 'Changes', () => send('whole'));
  controls.append(make('saving', '', 'span'));
  add('later', 'Later', () => send('later'));
  add('cancel', 'Cancel', () => send('cancel'));
  add('submit', 'Submit', () => send('submit', {asks: false}));
  bar.append(controls, make('problem'));
  add('again', 'Not saved, try again', () => send('again'), bar);
  document.body.prepend(bar);
  new ResizeObserver(() => {
    document.body.style.setProperty('--bar-height', `${bar.offsetHeight}px`);
    if (view) tellShown();
  }).observe(bar);
};
let savingTimer = 0;
const drawBar = () => {
  if (content.strip) return;
  if (!bar.isConnected) buildBar();
  const {notes, cards, unanswered, open, alert, problem, unsaved, saving, submit, cancel, away, whole, wholeFits} = state.bar;
  const {parts, file} = barButtons;
  parts.hidden = view.parts().length < 2;
  file.disabled = !!state.pause || !state.bar.fileNote;
  barButtons.notes.lastChild.textContent = notes || '';
  barButtons.notes.disabled = !notes;
  barButtons.questions.hidden = !cards;
  barButtons.questions.lastChild.textContent = unanswered || '';
  const isHiding = document.body.classList.contains('notes-off');
  barButtons.hide.classList.toggle('on', isHiding);
  barButtons.hide.setAttribute('aria-label', isHiding ? 'Show notes' : 'Hide notes');
  barButtons.hide.disabled = !notes && !cards;
  barButtons.whole.hidden = !wholeFits;
  barButtons.whole.classList.toggle('on', !whole);
  barButtons.again.textContent = 'Not saved, try again';
  barButtons.later.textContent = 'Later';
  barButtons.later.hidden = !away;
  // the app's own ✕ is above it until there is something to confirm
  barButtons.cancel.hidden = alert !== 'cancel';
  barButtons.cancel.textContent = cancel;
  barButtons.submit.textContent = submit;
  if (open && !alert) barButtons.submit.append(make('open', String(open), 'span'));
  barButtons.submit.classList.toggle('held', open > 0);
  const before = bar.offsetHeight, at = scrollY;
  // the question takes the bar over, so a second tap meets the button that asked and never another one
  bar.dataset.alert = alert || '';
  barButtons.again.hidden = !unsaved;
  bar.querySelector('.problem').textContent = unsaved ? '' : problem || '';
  // a message that comes or goes leaves the text where it was
  const grown = bar.offsetHeight - before;
  if (grown && at > 0) scrollTo({top: at + grown, behavior: 'instant'});
  const wait = bar.querySelector('.saving');
  wait.textContent = '';
  clearTimeout(savingTimer);
  if (saving && !problem) savingTimer = setTimeout(() => { wait.textContent = 'Saving'; }, 1000);
};

// MARK: keys

const back = () => {
  if (listKind) return closeList();
  const open = editor();
  if (open) return send('cancelEdit', {editor: open.editor.id});
  // out of the card first, back to its line
  const card = stop && isItem(stop.el) && !stop.el.classList.contains('k-note') && view.isShown(stop.el);
  if (card) {
    const line = view.lineOf(drawn.get(stop.el.dataset.key).item) || view.lines()[0];
    if (line) return setStop({el: line}, false);
  }
  send('cancel');
};
const writeFileNote = () => {
  if (!stop?.el || !view.isShown(stop.el)) firstOnScreen();
  write(view.fileTarget());
};
const noteAtStop = (more = {}) => {
  settleStop();
  if (!stop?.el) return;
  const line = isItem(stop.el) ? view.lineOf(drawn.get(stop.el.dataset.key).item) : stop.el;
  if (line) write({...view.target(line), ...more});
};
document.addEventListener('keydown', (ev) => {
  if (!view || ev.isComposing) return;
  if (listKind && listEl.keys(ev)) return;
  if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey)) {
    ev.preventDefault();
    if (ev.repeat) return;
    const open = editor();
    return open ? send('save', {editor: open.editor.id, text: open.editor.area.value}) : send('submit', {asks: true});
  }
  if (ev.target.closest?.('textarea, input') || ev.metaKey || ev.ctrlKey || ev.altKey) return;
  // a held esc repeats, which would ask and confirm in one press
  if (ev.key === 'Escape') {
    ev.preventDefault();
    return ev.repeat ? undefined : back();
  }
  if (['Shift', 'CapsLock', 'Fn'].includes(ev.key)) return;
  // the keys that ask first confirm on their second press, and any other key takes the question back
  if (!['q', 'Q'].includes(ev.key)) send('key'); else if (ev.repeat) return;
  const item = stop?.el && isItem(stop.el) && view.isShown(stop.el) ? drawn.get(stop.el.dataset.key)?.item : null;
  const choice = item && stop.choice !== undefined ? stop.el.querySelectorAll('.choice')[stop.choice] : null;
  const act = {
    j: () => step(1), k: () => step(-1), ArrowDown: () => step(1), ArrowUp: () => step(-1),
    a: () => noteAtStop(), A: writeFileNote,
    u: nextOpen, n: () => stepNote(1), p: () => stepNote(-1), '}': () => stepNote(1), '{': () => stepNote(-1),
    q: () => send('submit', {asks: true}), Q: () => send('cancel'), L: () => send('later'), t: () => openList('parts'),
    m: () => openList('notes'), i: () => openList('questions'), f: () => openList('parts'),
    s: toggleNotes, Tab: () => stepCard(ev.shiftKey ? -1 : 1),
    PageDown: () => turn(1), PageUp: () => turn(-1), Home: () => turn(-Infinity), End: () => turn(Infinity),
  }[ev.key];
  if (ev.key === ' ') {
    ev.preventDefault();
    if (choice && isUncovered(choice)) return send('choose', {card: item.card, index: stop.choice});
    return turn(ev.shiftKey ? -1 : 1);
  }
  if (ev.key === 'Enter') {
    ev.preventDefault();
    return item ? write({key: item.key}) : noteAtStop();
  }
  if (content.format === 'diff' && ev.key === 'c') return noteAtStop({change: true});
  if (content.format === 'diff' && ev.key === 'v') return send('whole');
  if (!act) return;
  ev.preventDefault();
  act();
});
document.addEventListener('click', (ev) => {
  const link = ev.target.closest?.('a[href]');
  if (!link) return;
  ev.preventDefault();
  send('open', {url: link.getAttribute('href')});
}, true);

// MARK: a text laid out in the page itself, with the cards between its lines

// topOf is where a card with no line on the page goes, and part the one open part of a text shown in parts
const flow = (sheet, lineSelector, {topOf, part = () => document} = {}) => {
  if (!topOf) {
    const top = make('top');
    sheet.before(top);
    topOf = () => top;
  }
  const visibleTop = () => bar.getBoundingClientRect().bottom;
  // review.css keeps a card as wide as the visible part of its table; a size container would move the row's mark before iOS 18.4
  const rooms = new ResizeObserver((all) => all.forEach(({ target }) => target.style.setProperty('--room', `${target.clientWidth}px`)));
  const host = (d, line) => {
    if (line?.tagName !== 'TR') return d.el;
    // a table takes only rows between its rows
    if (!d.row) {
      d.row = make('slot', '', 'tr');
      d.row.append(make('', '', 'td'));
      d.row.firstChild.append(d.el);
    }
    rooms.observe(line.closest('table'));
    d.row.firstChild.colSpan = line.children.length;
    return d.row;
  };
  return {
    unmark: () => document.querySelectorAll('.cur').forEach((el) => el.classList.remove('cur')),
    near: (all, el, by) => {
      const at = all.findLastIndex((other) => other.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
      return by > 0 ? at : at + 1;
    },
    holds: () => true,
    uncover() {},
    mark: (el) => el.classList.add('cur'),
    lines: () => Array.from(part().querySelectorAll(lineSelector)),
    // a note of the user's own is no stop, as on a Mac
    stops: () => Array.from(part().querySelectorAll(document.body.classList.contains('notes-off') ? lineSelector : `${lineSelector}, .item:not(.k-note)`)),
    order: () => Array.from(document.querySelectorAll(`${lineSelector}, .item`)),
    put(all) {
      const last = new Map();
      for (const el of sheet.querySelectorAll('[data-noted]')) delete el.dataset.noted;
      for (const d of all) {
        const line = this.lineOf(d.item);
        if (!line) {
          const top = topOf(d.item), before = last.get(top);
          if (before ? before.nextElementSibling !== d.el : top.firstElementChild !== d.el) before ? before.after(d.el) : top.prepend(d.el);
          last.set(top, d.el);
          continue;
        }
        if (!d.item.open && line.dataset.noted !== 'note') line.dataset.noted = d.item.kind;
        const el = host(d, line), after = last.get(line) || line;
        if (after.nextElementSibling !== el) after.after(el);
        last.set(line, el);
      }
    },
    remove: (d) => (d.row || d.el).remove(),
    relayout() {},
    place() {
      const el = this.lines().find((line) => this.isShown(line));
      return el && {line: el.dataset.ls, top: el.getBoundingClientRect().top};
    },
    restore({line, top}) {
      const el = this.lines().find((other) => Number(other.dataset.ls) >= Number(line));
      if (el) scrollBy({top: el.getBoundingClientRect().top - top, behavior: 'instant'});
    },
    isShown: (el) => {
      const r = el.getBoundingClientRect();
      return r.height > 0 && r.bottom > visibleTop() && r.top < innerHeight;
    },
    reveal(el, choice) {
      const node = choice && el.offsetHeight > innerHeight - visibleTop() - 16 ? choice : el;
      const r = node.getBoundingClientRect(), from = visibleTop() + 8, to = innerHeight - 8;
      if (r.top < from || r.height > to - from) scrollBy({top: r.top - from, behavior: 'instant'});
      else if (r.bottom > to) scrollBy({top: r.bottom - to, behavior: 'instant'});
    },
    // typing grows an editor, which then keeps only its end in view
    revealEditor(el, isTyping) {
      const isShort = document.body.classList.contains('short');
      // WebKit follows the caret, and here nothing but the text fits
      if (isShort && isTyping) return;
      if (isShort) el = editor().editor.area;
      const r = el.getBoundingClientRect(), from = visibleTop() + 8, to = visibleShift() + visualViewport.height - 8;
      if (isShort) return scrollBy({top: el.value ? r.bottom - to : r.top - from, behavior: 'instant'});
      const line = this.lineOf(editor().item)?.getBoundingClientRect().top ?? r.top;
      const under = (r.bottom - line > to - from ? r.top : line) - from, over = r.bottom - to;
      if (over > 0) scrollBy({top: over, behavior: 'instant'});
      else if (under < 0 && !isTyping) scrollBy({top: Math.max(under, over), behavior: 'instant'});
    },
    page(by) {
      const before = scrollY;
      scrollBy({top: Number.isFinite(by) ? by * (innerHeight - visibleTop()) * 0.9 : Math.sign(by) * document.documentElement.scrollHeight, behavior: 'instant'});
      return scrollY !== before;
    },
    parts: () => [],
    currentPart: () => 0,
    goPart: (part) => {
      setStop({el: part.line || null}, false);
      scrollBy({top: part.el.getBoundingClientRect().top - visibleTop() - 8, behavior: 'instant'});
    },
    isExact: () => false,
    isRead: () => true,
    isCovered: () => false,
  };
};
// a click on a line is a note on it, unless it ends a selection or belongs to something on the line
const writeOnClick = (sheet, selector) => sheet.addEventListener('click', (ev) => {
  if (ev.target.closest('a, .item') || String(getSelection())) return;
  const line = ev.target.closest(selector);
  if (!line) return;
  if (!editor()) setStop({el: line}, false);
  write(view.target(line, ev));
});

// MARK: what the app calls

globalThis.agtermReview = {
  // load lays a text out; a second one is the same review with other lines shown, whose top line stays where it was
  load(next) {
    const place = view?.place?.(), open = editor(), isMoved = !!content && content.path !== next.path;
    if (isMoved) {
      closeList();
      if (content.path) parted = {path: content.path, place};
    }
    kept = open ? {id: open.editor.id, text: open.editor.area.value} : null;
    if (view) for (const d of drawn.values()) view.remove(d);
    drawn.clear();
    stop = null;
    content = next;
    // the old sheet goes with what listened to it
    const sheet = make();
    sheet.id = 'sheet';
    document.querySelector('body > .top')?.remove();
    document.getElementById('sheet').replaceWith(sheet);
    if (isMoved) scrollTo({top: 0, behavior: 'instant'});
    cardText = markdown({breaks: true}, content.pictures);
    document.body.dataset.format = content.format;
    return Promise.resolve(formats[content.format]()).then((made) => {
      view = made;
      const isDiff = content.format === 'diff';
      if (isDiff && !isMoved && place) view.restore(place);
      returning = !isDiff && isMoved && parted?.path === content.path ? parted.place : null;
      tellShown();
    });
  },
  state(next) {
    state = next;
    draw();
    if (returning) view.restore?.(returning);
    returning = null;
  },
  // last is the text in the open editor, if there is one, which takes no more until the app has dealt with `flush`, if any
  last(flush) {
    frozen = Math.max(frozen, flush);
    const open = editor();
    if (!open) return kept ? {editor: kept.id, text: kept.text} : {};
    if (flush) open.editor.area.readOnly = true;
    return {editor: open.editor.id, text: open.editor.area.value};
  },
  // list opens or closes a list; true when it opened
  list(kind) {
    openList(kind);
    return listKind === kind;
  },
  toggleNotes,
  fileNote: writeFileNote,
  // unanswered goes to the first of `keys`; true when it opens that one's editor
  unanswered(keys) {
    showNotes(true);
    const first = listed().find((item) => keys.includes(item.key));
    if (!first) return false;
    const writes = !content.cards[first.card].options.length;
    goTo(first, writes);
    return writes;
  },
  // show goes to an item once its file is on the page, and opens its text with `writes`
  show(key, writes) {
    if (drawn.has(key)) goTo(drawn.get(key).item, writes);
  },
  back,
  theme: () => view?.theme?.(),
};
const revealOpen = () => {
  // a phone on its side leaves about one line over the keyboard, which the bar would take
  // the page of the cards alone is that low by itself
  document.body.classList.toggle('short', touch && visualViewport.height < 140 && (content?.format !== 'cards' || !!editor()));
  const open = editor();
  if (!open || !view) return;
  view.relayout();
  view.revealEditor(open.editor.el);
};
let revealTimer = 0;
visualViewport.addEventListener('resize', () => {
  revealOpen();
  // iOS scrolls to the field on its own while its keyboard rises, at times past it
  clearTimeout(revealTimer);
  if (touch) revealTimer = setTimeout(revealOpen, 300);
});
send('ready');
