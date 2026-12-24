// inlined at the top of the page script of page.html and render.html, which each define what it calls:
//   relayout()           after an editor or card changes height
//   reveal(el, block)    show a card and scroll to it
//   revealEditor(ed)     scroll to an editor just opened
//   NOTE_PLACEHOLDER
//   cardAnswered(n)      an answer changed
//   cardClicked(n)       a click anywhere in a card, before it opens the reply
//   cardFocused(n)       the keyboard is in a card; its block becomes the current one
//   cardTargetShown(n)   the inbox is about to show a card
//   fitArea(ta), noteKeys(), openToc(), openNotes()
// both pages load markdown-it before it
// call these from inside functions only: none is initialized while this code's top level runs
const data = JSON.parse(document.getElementById('doc-data').textContent);
// match agterm's sidebar with an opaque page surface; the terminal look keeps the terminal's own background
(() => {
  if (data.style === 'terminal') return;
  const cs = getComputedStyle(document.documentElement);
  const rgb = (name) => {
    const m = /^#([0-9a-f]{6})$/i.exec(cs.getPropertyValue(name).trim());
    return m ? [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16)) : null;
  };
  const mix = (a, b, t) => a.map((c, i) => Math.round(c * (1 - t) + b[i] * t));
  const hex = (c) => '#' + c.map((v) => v.toString(16).padStart(2, '0')).join('');
  const bg = rgb('--agterm-background');
  const fg = rgb('--agterm-foreground');
  if (!bg) return;
  const shift = Number(data.sidebar_shift) || 0;
  const page = mix(bg, shift >= 0 ? [0, 0, 0] : [255, 255, 255], Math.abs(shift));
  document.documentElement.style.setProperty('--page', hex(page));
  if (!fg) return;
  document.documentElement.style.setProperty('--hairline', hex(mix(page, fg, 0.1)));
  document.documentElement.style.setProperty('--bar', hex(mix(page, fg, 0.06)));
})();

const notes = new Map();
const storeKey = 'webrev:' + data.nonce;
let editing = null;
let cur = null;
const label = (ls, le) => (ls === le ? String(ls) : ls + '-' + le);
const shownName = data.title || data.path;
const slash = data.title ? -1 : data.path.lastIndexOf('/');
document.getElementById('path').innerHTML = '<span class="dir"></span><span class="base"></span>';
document.querySelector('#path .dir').textContent = shownName.slice(0, slash + 1);
document.querySelector('#path .base').textContent = shownName.slice(slash + 1);
const showError = (e) => { document.getElementById('error').textContent = String(e && e.message ? e.message : e); };
const keyLines = (k) => label(...k.split('-').map(Number));

const save = () => {
  try { localStorage.setItem(storeKey, JSON.stringify(Array.from(notes.entries()))); } catch (e) { /* storage is optional */ }
};
const clearSaved = () => {
  try {
    for (const k of [storeKey, storeKey + ':answers', storeKey + ':seeded']) localStorage.removeItem(k);
  } catch (e) { /* storage is optional */ }
};

const agentNotes = data.agent_notes || [];
const answers = new Map();
const answersKey = storeKey + ':answers';
const seededKey = storeKey + ':seeded';
const cardOf = new Map();
const openerOf = new Map();
let usedCard = null;
const spanText = (n) => (n.lines.length ? label(n.lines[0], n.lines[1]) : null);
const isAnswer = (a) => !!a.none || a.picks.length > 0 || a.text.trim() !== '';
const hasAnswer = (n) => answers.has(n.id) && isAnswer(answers.get(n.id));
// ids still holding their checked options as seeded: an answer, but nothing the user entered to confirm or discard
const seeded = new Set();
const userAnswered = (n) => hasAnswer(n) && !seeded.has(n.id);
const unanswered = () => agentNotes.filter((n) => n.kind === 'question' && !hasAnswer(n));
const blocking = () => (notes.has('file') ? [] : unanswered());
const saveAnswers = () => {
  try {
    localStorage.setItem(answersKey, JSON.stringify(Array.from(answers.entries())));
    localStorage.setItem(seededKey, JSON.stringify(Array.from(seeded)));
  } catch (e) { /* storage is optional */ }
};

// checked options are the answer only on a first load; once anything is saved, the saved answers win,
// so options the user cleared stay cleared across a reload
const restoreAnswers = () => {
  let saved = null;
  try { saved = localStorage.getItem(answersKey); } catch (e) { /* storage is optional */ }
  if (saved === null) {
    for (const n of agentNotes) {
      const picks = n.options.filter((o) => o.checked).map((o) => o.label);
      if (!picks.length) continue;
      answers.set(n.id, {picks, text: ''});
      seeded.add(n.id);
    }
    return;
  }
  try {
    const ids = new Set(agentNotes.map((n) => n.id));
    for (const [k, v] of JSON.parse(saved)) if (ids.has(k)) answers.set(k, v);
    for (const k of JSON.parse(localStorage.getItem(seededKey) || '[]')) if (answers.has(k)) seeded.add(k);
  } catch (e) { /* storage is optional */ }
};

const updateCount = () => {
  const c = notes.size;
  const el = document.getElementById('count');
  el.querySelector('.n').textContent = c;
  el.disabled = c === 0;
};
const updateAgentCount = () => {
  document.querySelector('#inbox-btn .n').textContent = unanswered().length;
};

const closeEditor = () => {
  if (!editing) return;
  editing.host.remove();
  const done = editing.done;
  editing = null;
  done();
};

// an open editor keeps the keyboard until saved or cancelled; opening another would drop its unsaved text
const openTarget = (target) => {
  if (editing) { editing.ta.focus(); return; }
  disarmSubmit();
  disarmCancel();
  const ed = document.createElement('div');
  ed.className = 'editor';
  ed.innerHTML = '<textarea></textarea><div class="row">' +
    '<button type="button" class="primary" data-act="save">Save</button>' +
    '<button type="button" data-act="cancel">Cancel</button>' +
    '<button type="button" class="danger" data-act="delete">Delete</button>' +
    '<span class="hint">⌘↵ save · esc cancel</span></div>';
  const ta = ed.querySelector('textarea');
  ta.placeholder = target.placeholder || NOTE_PLACEHOLDER;
  ta.value = target.value();
  if (!target.saved()) ed.querySelector('[data-act="delete"]').remove();
  const host = target.place(ed);
  const commit = () => { target.store(ta.value.replace(/\s+$/, '')); closeEditor(); };
  editing = {agent: target.agent, host, ta, commit, counted: target.counted, done: target.done};
  relayout();
  ed.addEventListener('click', (ev) => {
    ev.stopPropagation();
    const act = ev.target.dataset && ev.target.dataset.act;
    if (act === 'save') commit();
    if (act === 'cancel') closeEditor();
    if (act === 'delete') { target.store(''); closeEditor(); }
  });
  // stopPropagation keeps the page-level ⌘↵ from submitting the review right after this save closes the editor
  ta.addEventListener('keydown', (ev) => {
    if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey)) { ev.preventDefault(); ev.stopPropagation(); commit(); }
    if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); closeEditor(); }
  });
  const fit = () => { fitArea(ta); if (target.draft) target.draft(ta.value); relayout(); };
  ta.addEventListener('input', fit);
  fit();
  ta.focus();
  revealEditor(ed);
};

const cardMd = window.markdownit({html: false, linkify: true, breaks: true});
// a file name such as webrev.py or README.md also reads as a domain
cardMd.linkify.set({fuzzyLink: false, fuzzyEmail: false});
// an image becomes a link, so a card loads nothing over the network; showMarkdown shows the picture of a local one
cardMd.renderer.rules.image = (tk, i, opts, env, self) =>
  '<a href="' + cardMd.utils.escapeHtml(tk[i].attrGet('src')) + '">'
  + cardMd.utils.escapeHtml(self.renderInlineAsText(tk[i].children, opts, env)) + '</a>';
const pictures = new Map(Object.entries(data.pictures || {}).map(([ref, src]) => [cardMd.normalizeLink(ref), src]));
// agterm opens only web links from a page, and an about: link would replace it, so no other link stays one
const showMarkdown = (el, html) => {
  el.innerHTML = html;
  for (const a of el.querySelectorAll('a')) {
    const href = a.getAttribute('href');
    const path = cardMd.normalizeLinkText(href);
    if (!a.textContent.trim()) a.textContent = path;
    const src = pictures.get(href);
    if (!src) {
      if (/^https?:/i.test(href)) continue;
      if (a.textContent !== path) a.append(' (' + path + ')');
      a.replaceWith(...a.childNodes);
      continue;
    }
    const img = document.createElement('img');
    img.alt = img.title = a.textContent;
    img.addEventListener('load', () => relayout());
    img.src = src;
    const block = a.closest('p, li, td, th, h1, h2, h3, h4, h5, h6') || el;
    block.insertBefore(img, block.querySelector(':scope > :is(ul, ol)'));
    a.replaceWith(...a.childNodes);
  }
};

const labelLines = (card, n) => {
  const at = document.createElement('div');
  at.className = 'an-at';
  at.textContent = 'line ' + spanText(n);
  card.prepend(at);
};
const buildCard = (n) => {
  const card = document.createElement('div');
  card.className = 'agent-note k-' + n.kind;
  card.dataset.agent = n.id;
  card.innerHTML = '<div class="an-text" tabindex="0"></div>';
  const prompt = card.querySelector('.an-text');
  showMarkdown(prompt, cardMd.render(n.text));
  // markdown reads a note such as "[nit]: typo" as a link definition and renders nothing
  if (!prompt.textContent.trim()) prompt.textContent = n.text;
  const get = () => answers.get(n.id) || {picks: [], text: ''};
  const set = (patch) => {
    const next = {...get(), ...patch};
    // committing a reply editor stores its text even when unchanged, which is not the user changing the card
    if (JSON.stringify(next) !== JSON.stringify(get())) seeded.delete(n.id);
    if (isAnswer(next)) answers.set(n.id, next); else answers.delete(n.id);
    disarmSubmit();
    disarmCancel();
    card.classList.toggle('missing', card.classList.contains('missing') && !hasAnswer(n));
    cardAnswered(n);
    saveAnswers();
    updateAgentCount();
    liftRefusal();
  };
  const inputs = [];
  let allBtn = null;
  let noneBox = null;
  // a typed answer replaces a single pick, so the radios show none while a draft has text
  const showPicks = (draft = '') => {
    const picks = n.multi || !draft.trim() ? get().picks : [];
    for (const i of inputs) i.checked = picks.includes(i.value);
    if (noneBox) noneBox.checked = !!get().none;
    if (allBtn) allBtn.textContent = inputs.every((i) => i.checked) ? 'unselect all' : 'select all';
  };
  const reply = document.createElement('div');
  const target = {
    agent: n.id,
    placeholder: n.kind === 'question' ? 'your answer' : 'reply',
    value: () => get().text,
    saved: () => get().text !== '',
    counted: () => userAnswered(n),
    place: (ed) => { reply.replaceChildren(ed); return ed; },
    store: (v) => set(n.multi || !v.trim() ? {text: v} : {text: v, picks: []}),
    draft: (v) => showPicks(v),
    done: () => { showPicks(); renderReply(); relayout(); },
  };
  const open = () => {
    if (editing && editing.agent !== n.id) editing.commit();
    openTarget(target);
  };
  const renderReply = () => {
    const text = get().text;
    if (text) {
      const r = document.createElement('div');
      r.className = 'note an-reply';
      r.innerHTML = '<span class="text"></span>';
      r.querySelector('.text').textContent = text;
      r.addEventListener('click', () => { if (!String(window.getSelection())) open(); });
      reply.replaceChildren(r);
      return;
    }
    reply.replaceChildren();
  };
  if (n.options.length) {
    const opts = document.createElement('div');
    opts.className = 'an-opts';
    const addRow = (text) => {
      const row = document.createElement('label');
      row.className = 'an-opt';
      row.innerHTML = '<input><span class="an-words"><span class="an-label"></span><span class="an-gap"> </span><span class="an-desc"></span></span>';
      const input = row.querySelector('input');
      input.type = n.multi ? 'checkbox' : 'radio';
      input.name = 'agent-' + n.id;
      showMarkdown(row.querySelector('.an-label'), cardMd.renderInline(text));
      input.addEventListener('keydown', (ev) => {
        if (ev.key === 'Enter' && !ev.metaKey && !ev.ctrlKey && !ev.altKey) { ev.preventDefault(); open(); }
      });
      opts.appendChild(row);
      return {row, input};
    };
    for (const o of n.options) {
      const {row, input} = addRow(o.label);
      input.value = o.label;
      inputs.push(input);
      showMarkdown(row.querySelector('.an-desc'), cardMd.renderInline(o.description));
      if (o.recommended) {
        const tag = document.createElement('span');
        tag.className = 'an-rec';
        tag.textContent = 'recommended';
        const gap = document.createElement('span');
        gap.className = 'an-gap';
        gap.textContent = ' ';
        row.querySelector('.an-label').after(gap, tag);
      }
    }
    if (n.multi) {
      // kept out of inputs, which are the note's own options
      noneBox = addRow('none of these').input;
      allBtn = document.createElement('button');
      allBtn.type = 'button';
      allBtn.className = 'an-all';
      allBtn.addEventListener('click', () => {
        // a click on a button does not focus it in macOS WebKit, so the focusin commit does not run
        if (editing && editing.agent !== n.id) editing.commit();
        set({none: false, picks: inputs.every((i) => i.checked) ? [] : inputs.map((i) => i.value)});
        showPicks();
      });
      opts.appendChild(allBtn);
    }
    // a radio cannot be unchecked natively, so a click on the picked one clears it; a radio picked while
    // this card's answer is being typed drops that draft, or a later submit would save it over the pick
    opts.addEventListener('click', (ev) => {
      const input = ev.target.closest('input');
      if (!input) return;
      // macOS WebKit does not focus a radio or checkbox on a mouse click, which leaves Enter and focusin with nothing
      input.focus({preventScroll: true});
      if (n.multi) {
        const none = input === noneBox && input.checked;
        set({none, picks: none ? [] : inputs.filter((i) => i.checked).map((i) => i.value)});
        showPicks();
        return;
      }
      const drafting = !!editing && editing.agent === n.id;
      if (drafting) closeEditor();
      const picked = get().picks;
      set({picks: !drafting && picked.length === 1 && picked[0] === input.value ? [] : [input.value], text: ''});
      showPicks();
      renderReply();
      relayout();
    });
    card.appendChild(opts);
  }
  card.appendChild(reply);
  showPicks();
  renderReply();
  openerOf.set(n.id, open);
  prompt.addEventListener('keydown', (ev) => {
    if (editing || ev.target !== prompt) return;
    if ((ev.key === 'Enter' || ev.key === ' ') && !ev.metaKey && !ev.ctrlKey && !ev.altKey) { ev.preventDefault(); open(); }
  });
  // the prompt is left out, since saving on its mousedown can move the card before the click lands
  card.addEventListener('focusin', (ev) => {
    usedCard = card;
    cardFocused(n);
    if (editing && editing.agent !== n.id && ev.target !== prompt) editing.commit();
  });
  card.addEventListener('click', (ev) => {
    ev.stopPropagation();
    usedCard = card;
    cardClicked(n);
    if (ev.target.closest('a, .an-opts, .editor, .an-reply') || String(window.getSelection())) return;
    open();
  });
  return card;
};

// with agent notes the result is json, so a reply can never be read as one of the user's notes
const result = () => {
  const own = noteKeys().map((k) => ({lines: k === 'file' ? null : keyLines(k), text: notes.get(k)}));
  const open = new Set(unanswered());
  const replies = agentNotes.filter((n) => open.has(n) || hasAnswer(n)).map((n) => {
    if (open.has(n)) return {id: n.id, lines: spanText(n), picks: [], text: 'no choice yet, see the file note', deferred: true};
    const a = answers.get(n.id);
    return {id: n.id, lines: spanText(n), picks: a.picks, text: a.text.replace(/\s+$/, ''), ...(a.none && {none: true})};
  });
  return JSON.stringify({path: data.path, notes: own, replies});
};

// revdiff output format: "## path:line ( )" for context lines, "## path (file-level)" for file notes
const output = () => {
  const body = (t) => t.split('\n').map((l) => (l.trimStart().startsWith('## ') ? ' ' + l : l)).join('\n');
  return noteKeys().map((k) => {
    const head = k === 'file' ? '## ' + data.path + ' (file-level)' : '## ' + data.path + ':' + keyLines(k) + ' ( )';
    return head + '\n' + body(notes.get(k)) + '\n';
  }).join('\n');
};

const submitBtn = document.getElementById('submit-btn');
const submitKey = submitBtn.querySelector('.key').outerHTML;
const restSubmit = () => {
  const n = blocking().length;
  submitBtn.classList.toggle('held', n > 0);
  submitBtn.innerHTML = '<span class="lbl">Submit</span>' + (n ? '<span class="open">' + n + '</span>' : '') + submitKey;
  if (n) submitBtn.setAttribute('aria-label', 'Submit, ' + n + ' unanswered'); else submitBtn.removeAttribute('aria-label');
};
// takes the focus anew when the element has it already, since only a focusin makes the card's block current again
const focusIn = (el) => {
  if (document.activeElement === el) el.blur();
  el.focus({preventScroll: true});
};
let blocked = null;
const refuseSubmit = (open) => {
  for (const n of open) cardOf.get(n.id).classList.add('missing');
  clearTimeout(blocked);
  submitBtn.textContent = open.length + ' unanswered';
  submitBtn.removeAttribute('aria-label');
  blocked = setTimeout(() => { blocked = null; restSubmit(); }, 3000);
  const first = cardOf.get(open[0].id);
  if (first.querySelector('input')) { goCard(first, 'input'); return; }
  reveal(first, 'center');
  openerOf.get(open[0].id)();
};
// the rendered page disables Submit until its saved notes and cards are in, or an early press would submit without them
const submit = () => {
  if (submitBtn.disabled) return;
  disarmCancel();
  if (editing) editing.commit();
  const open = blocking();
  if (open.length) { refuseSubmit(open); return; }
  const value = agentNotes.length ? result() : output();
  agterm.request('session.overlay.submit', {args: {value}}).then(clearSaved).catch(showError);
};
// ⌘↵ also saves a note, so with saved notes or answers the chord needs a second press within 3s;
// a click, q, or ⌘↵ with none saved, submits at once
let submitArmed = null;
const disarmSubmit = () => {
  if (!submitArmed) return;
  clearTimeout(submitArmed);
  submitArmed = null;
  restSubmit();
};
const keySubmit = () => {
  if (submitBtn.disabled) return;
  disarmCancel();
  if (blocking().length) { disarmSubmit(); submit(); return; }
  if (submitArmed || !(notes.size + agentNotes.filter(userAnswered).length)) { disarmSubmit(); submit(); return; }
  clearTimeout(blocked);
  blocked = null;
  submitBtn.textContent = 'Press ⌘↵ again';
  submitArmed = setTimeout(disarmSubmit, 3000);
};
// a refusal's outlines and count must not outlive what blocked the submit
const liftRefusal = () => {
  const open = blocking();
  if (!open.length) for (const c of document.querySelectorAll('.agent-note.missing')) c.classList.remove('missing');
  if (!blocked) { if (!submitArmed) restSubmit(); return; }
  if (open.length) {
    for (const n of open) cardOf.get(n.id).classList.add('missing');
    submitBtn.textContent = open.length + ' unanswered';
    return;
  }
  clearTimeout(blocked);
  blocked = null;
  restSubmit();
};
const cancelBtn = document.getElementById('cancel-btn');
const cancelLabel = cancelBtn.innerHTML;
const phone = matchMedia('(max-width: 600px) and (pointer: coarse)');
let cancelArmed = null;
const disarmCancel = () => {
  if (!cancelArmed) return;
  clearTimeout(cancelArmed);
  cancelArmed = null;
  cancelBtn.innerHTML = cancelLabel;
  cancelBtn.classList.remove('danger');
  submitBtn.style.flex = submitBtn.style.minWidth = submitBtn.style.overflow = '';
};
// on a phone the question hides the other buttons and the two left grow to fill the bar, which slides Submit
// over Cancel's place, so a second tap there would submit; Submit keeps the left edge it had instead
const pinSubmit = () => {
  const left = submitBtn.getBoundingClientRect().left;
  const bar = submitBtn.parentElement;
  const end = bar.getBoundingClientRect().right - parseFloat(getComputedStyle(bar).paddingRight);
  submitBtn.style.flex = '0 0 ' + Math.max(0, end - left) + 'px';
  submitBtn.style.minWidth = '0';
  submitBtn.style.overflow = 'hidden';
};
const cancel = () => {
  disarmSubmit();
  // js dialogs are refused in the overlay, so a second click or esc confirms discarding notes
  const draft = editing && !editing.counted() && editing.ta.value.trim() ? 1 : 0;
  const pending = notes.size + draft + agentNotes.filter(userAnswered).length;
  if (pending && !cancelArmed) {
    if (phone.matches) pinSubmit();
    cancelBtn.textContent = 'Discard ' + pending + (pending === 1 ? ' note?' : ' notes?');
    cancelBtn.classList.add('danger');
    cancelArmed = setTimeout(disarmCancel, 3000);
    return;
  }
  clearSaved();
  agterm.request('session.overlay.close', {}).catch(showError);
};

// one popup serves the heading list, the note list and the inbox; a source supplies {label, text, level, go} items,
// with an optional cls
const tocEl = document.getElementById('toc');
const tocQuery = tocEl.querySelector('.toc-q');
const tocList = tocEl.querySelector('.toc-list');
const tocBtn = document.getElementById('toc-btn');
const countBtn = document.getElementById('count');
let pickItems = [];
let tocShown = [];
let tocSel = 0;
let tocHome = 0;

// subsequence match, leftmost per letter; runs and word starts score higher, an earlier first hit breaks ties
const fuzzy = (query, text) => {
  const t = text.toLowerCase();
  const pos = [];
  let score = 0;
  let from = 0;
  for (const ch of query.toLowerCase().replace(/\s+/g, '')) {
    const at = t.indexOf(ch, from);
    if (at < 0) return null;
    score += 1;
    if (pos.length && at === pos[pos.length - 1] + 1) score += 3;
    if (at === 0 || /[\s\-_/.(]/.test(t[at - 1])) score += 2;
    pos.push(at);
    from = at + 1;
  }
  return {score: score - pos[0] * 0.01, pos};
};
const buildItem = (it) => {
  const el = document.createElement('div');
  el.className = 'toc-item l' + it.level + (it.cls ? ' ' + it.cls : '');
  el.innerHTML = '<span class="ln"></span><span class="t"></span>';
  el.querySelector('.ln').textContent = it.label;
  el.querySelector('.t').style.paddingLeft = (it.level - 1) * 16 + 'px';
  el.addEventListener('click', () => jumpPick(it));
  return {...it, el};
};
const paintTitle = (it, pos) => {
  const t = it.el.querySelector('.t');
  t.textContent = '';
  const hits = new Set(pos);
  for (let n = 0; n < it.text.length; n++) {
    if (!hits.has(n)) { t.append(it.text[n]); continue; }
    const b = document.createElement('b');
    b.className = 'hit';
    b.textContent = it.text[n];
    t.append(b);
  }
};
const filterPick = (query) => {
  const q = query.trim();
  const all = pickItems.map((it, i) => i);
  const matches = q ? all.map((i) => ({i, m: fuzzy(q, pickItems[i].text)})).filter((x) => x.m) : all.map((i) => ({i, m: {score: 0, pos: []}}));
  if (q) matches.sort((a, b) => b.m.score - a.m.score || a.i - b.i);
  tocShown = matches.map((x) => x.i);
  tocList.textContent = '';
  for (const x of matches) {
    paintTitle(pickItems[x.i], x.m.pos);
    tocList.append(pickItems[x.i].el);
  }
  if (!matches.length) tocList.innerHTML = '<div class="toc-empty">No matches</div>';
};
const selectToc = (n) => {
  if (!tocShown.length) return;
  tocSel = Math.max(0, Math.min(n, tocShown.length - 1));
  pickItems.forEach((it, i) => it.el.classList.toggle('sel', i === tocShown[tocSel]));
  pickItems[tocShown[tocSel]].el.scrollIntoView({block: 'nearest'});
};
const openPick = (items, home, placeholder) => {
  if (editing || !items.length) return;
  disarmSubmit();
  disarmCancel();
  pickItems = items.map(buildItem);
  tocList.style.setProperty('--ln', Math.max(...items.map((it) => String(it.label).length)) + 'ch');
  tocHome = home;
  tocQuery.value = '';
  tocQuery.placeholder = placeholder;
  filterPick('');
  tocEl.hidden = false;
  selectToc(tocHome);
  // a touch screen would raise its keyboard over half the list, so the list takes the focus there, which also keeps
  // a hardware keyboard's Space and Enter off a choice behind it; a typed letter moves to the search box in tocKeys
  if (matchMedia('(pointer: coarse)').matches) tocList.focus({preventScroll: true}); else tocQuery.focus();
};
const closeToc = () => { tocEl.hidden = true; tocQuery.blur(); };
const jumpPick = (it) => { closeToc(); it.go(); };

const goCard = (card, focus) => {
  reveal(card, 'center');
  const el = card.querySelector(focus);
  const row = el.closest('.an-opt');
  // a card or a choice taller than the view can leave the control out of it, where Space would pick unseen
  if (row) { reveal(row, 'nearest'); reveal(el, 'nearest'); }
  focusIn(el);
};
const cardStops = (card) => {
  const choices = Array.from(card.querySelectorAll('.an-opts :is(input, button)'));
  return choices.length ? choices : [card.querySelector('.an-text')];
};
// a focused card counts only while its block is the current one, since the mouse moves that on without taking the focus.
// a question's own text is no stop and stands just before its first choice; a link counts as the choice or text it is in
const stopAt = (stops, dir, blockOf) => {
  const focused = document.activeElement;
  const card = focused.closest('.agent-note');
  if (!card || (blockOf.get(card.dataset.agent) || null) !== cur) return stops.indexOf(cur);
  const row = focused.closest('.an-opt');
  const at = row ? row.querySelector('input') : focused.closest('.an-text') || focused;
  if (stops.includes(at)) return stops.indexOf(at);
  const first = stops.indexOf(cardStops(card)[0]);
  return first < 0 ? stops.indexOf(cur) : first - (dir > 0 ? 1 : 0);
};
const goStop = (stop) => {
  // a rendered page can use the class name too
  if (!document.contains(stop) || !stop.closest('.agent-note')) {
    if (document.activeElement.closest('.agent-note')) document.activeElement.blur();
    setCur(stop);
    return;
  }
  const card = stop.closest('.agent-note');
  reveal(card, 'nearest');
  reveal(stop.closest('.an-opt') || stop, 'nearest');
  reveal(stop, 'nearest');
  focusIn(stop);
};
const openAgents = () => {
  const rank = (n) => (n.kind === 'question' ? (hasAnswer(n) ? 1 : 0) : n.kind === 'remark' ? 2 : 3);
  const at = (n) => (n.lines.length ? n.lines[0] : 0);
  // a card of a rendered page is built only once its frame has loaded
  const words = (n) => (cardOf.has(n.id) && cardOf.get(n.id).querySelector('.an-text').textContent.trim()) || n.text;
  const items = agentNotes.slice().sort((a, b) => rank(a) - rank(b) || at(a) - at(b)).map((n) => ({
    label: spanText(n) || 'file',
    text: words(n).split('\n')[0],
    level: 1,
    cls: 'k-' + n.kind + (rank(n) === 1 ? ' answered' : ''),
    go: () => {
      cardTargetShown(n);
      reveal(cardOf.get(n.id), 'center');
      openerOf.get(n.id)();
    },
  }));
  openPick(items, 0, 'search the inbox');
};

const wirePickers = () => {
  tocBtn.addEventListener('click', openToc);
  countBtn.addEventListener('click', openNotes);
  document.getElementById('inbox-btn').addEventListener('click', openAgents);
  tocEl.addEventListener('click', (ev) => { if (ev.target === tocEl) closeToc(); });
  tocQuery.addEventListener('input', () => {
    filterPick(tocQuery.value);
    selectToc(tocQuery.value.trim() ? 0 : tocHome);
  });
};
// letters type into the search box, so only navigation keys are taken; editing chords like cmd-a stay
const tocKeys = (ev) => {
  if (ev.key.length === 1 && ev.key !== ' ' && !ev.metaKey && !ev.ctrlKey && !ev.altKey && document.activeElement !== tocQuery) {
    tocQuery.focus();
    return;
  }
  const step = {ArrowDown: 1, ArrowUp: -1};
  if (ev.ctrlKey && (ev.key === 'n' || ev.key === 'p')) { ev.preventDefault(); selectToc(tocSel + (ev.key === 'n' ? 1 : -1)); return; }
  if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey || ev.altKey)) { ev.preventDefault(); return; }
  if (ev.key in step) { ev.preventDefault(); selectToc(tocSel + step[ev.key]); return; }
  if (ev.key === 'Enter') { ev.preventDefault(); if (tocShown.length) jumpPick(pickItems[tocShown[tocSel]]); return; }
  if (ev.key === 'Escape') { ev.preventDefault(); closeToc(); return; }
  if (ev.key === 'Tab') ev.preventDefault();
};

// the submit chord and the keys of a card or an unfocused open editor; true when the page must not act on the key itself
const noteKeyDown = (ev) => {
  const inCard = ev.target.closest && ev.target.closest('.agent-note');
  // a radio group picks on every arrow, with any modifier
  if (inCard && ev.target.type === 'radio' && ev.key.startsWith('Arrow')) ev.preventDefault();
  // a focused choice or card text keeps Space, Enter, Left, Right and Tab; a plain letter, Up, Down or a page key is a page shortcut
  const shortcut = !editing && !ev.metaKey && !ev.ctrlKey && !ev.altKey
    && ((ev.key.length === 1 && ev.key !== ' ') || ['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End'].includes(ev.key));
  // an open editor keeps the keyboard, except that a choice of its own card still takes these keys
  const choiceKey = inCard && ev.target.closest('.an-opts') && editing && editing.agent === inCard.dataset.agent
    && !ev.metaKey && !ev.ctrlKey && (!ev.altKey || ev.key === 'Tab')
    && ['Enter', ' ', 'Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight'].includes(ev.key);
  const editorKeys = editing && !editing.host.contains(ev.target) && !choiceKey;
  if (inCard && !shortcut && !editorKeys) {
    const own = editing && editing.agent === inCard.dataset.agent;
    if (ev.key === 'Escape') { ev.preventDefault(); if (own) closeEditor(); else ev.target.blur(); return true; }
    if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey)) {
      ev.preventDefault();
      if (own) editing.commit(); else if (!ev.repeat) keySubmit();
      return true;
    }
    if (!['Meta', 'Control', 'Shift', 'Alt'].includes(ev.key)) { disarmSubmit(); disarmCancel(); }
    return true;
  }
  // these leave the card behind, where a later Space would change an answer out of view
  if (inCard && shortcut && ['PageUp', 'PageDown', 'Home', 'End', 'n', 'p', 's'].includes(ev.key)) ev.target.blur();
  // selecting page text takes focus from an open note; keys go back to it, but copy stays with the selection
  if (editing && !editing.host.contains(document.activeElement)) {
    if (ev.key === 'Escape') { ev.preventDefault(); closeEditor(); return true; }
    if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey)) { ev.preventDefault(); editing.commit(); return true; }
    const chord = ev.metaKey || ev.ctrlKey;
    if (!['Meta', 'Control', 'Shift', 'Alt'].includes(ev.key) && (!chord || ev.key === 'v')) editing.ta.focus();
  }
  // a held chord auto-repeats, which would arm and confirm in one press
  if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey) && !editing) { ev.preventDefault(); if (!ev.repeat) keySubmit(); return true; }
  if (!['Meta', 'Control', 'Shift', 'Alt'].includes(ev.key)) disarmSubmit();
  if (!['Meta', 'Control', 'Shift', 'Alt', 'Escape', 'Q'].includes(ev.key)) disarmCancel();
  return false;
};
