// A rendered HTML page in a frame that runs no script and is not a part of this page: the cards float over it, beside
// the elements that came from their lines. The frame sends this page no events, so a layer over it takes the pointer
// and everything here that scrolls or changes a card calls schedule().
formats.html = async () => {
  document.documentElement.classList.add('framed');
  const stage = document.getElementById('sheet');
  const rail = make('rail');
  const pane = make('pane');
  const frame = make('', '', 'iframe');
  const cap = make('cap');
  const floats = make('floats');
  const topEl = make('');
  const fileSlot = make('slot file');
  const slots = make('');
  fileSlot.append(make('slot-head', 'file note'));
  fileSlot.hidden = true;
  topEl.id = 'top';
  slots.id = 'slots';
  topEl.append(fileSlot);
  floats.append(topEl, slots);
  pane.append(frame, cap, floats);
  stage.replaceChildren(rail, pane);
  frame.setAttribute('sandbox', 'allow-same-origin');
  frame.tabIndex = -1;
  frame.srcdoc = content.text;
  await new Promise((done) => frame.addEventListener('load', done, {once: true}));
  const doc = frame.contentDocument, win = frame.contentWindow;
  const selection = win.getSelection();

  // an element the page names like a built-in shadows it on the page's document and forms, so both are read
  // through the prototypes
  const dom = {};
  for (const [proto, names] of [
    [Node.prototype, ['contains', 'parentElement', 'textContent']],
    [Element.prototype, ['clientHeight', 'clientLeft', 'clientTop', 'clientWidth', 'getAttribute', 'getAttributeNS', 'getBoundingClientRect',
      'getClientRects', 'hasAttribute', 'localName', 'removeAttribute', 'scrollBy', 'scrollHeight', 'scrollIntoView', 'scrollLeft', 'scrollTop',
      'setAttribute', 'tagName']],
    [HTMLElement.prototype, ['offsetHeight', 'offsetWidth']],
    [Document.prototype, ['body', 'caretRangeFromPoint', 'createElement', 'createTreeWalker', 'documentElement', 'elementFromPoint', 'fonts', 'head', 'querySelector',
      'querySelectorAll']],
  ]) {
    for (const name of names) {
      const d = Object.getOwnPropertyDescriptor(proto, name);
      dom[name] = d.get ? (o) => d.get.call(o) : (o, ...args) => d.value.apply(o, args);
    }
  }
  const setAttr = (el, name, on) => (on ? dom.setAttribute(el, name, '') : dom.removeAttribute(el, name));

  // MARK: the lines of each element

  const rangeOf = new Map();
  const keyEls = new Map();
  const keyOf = (el) => { const r = rangeOf.get(el); return r ? `${r.first}-${r.last}` : null; };
  const visible = (el) => dom.getClientRects(el).length > 0;
  const depth = (el) => { let d = 0; for (let p = dom.parentElement(el); p; p = dom.parentElement(p)) d++; return d; };
  // elements that share their lines are reached by the innermost one, the first on a tie
  const keyEl = (key) => (keyEls.get(key) || []).filter(visible).reduce((best, el) => (!best || depth(el) > depth(best) ? el : best), null);

  // an end tag counts only when the browser applied it: its marker is outside the element, and every element that
  // started before the end tag is inside it
  const mapAnchors = () => {
    const anchors = [];
    for (let i = 0; i < content.anchors.length; i += 4) {
      const [first, tagEnd, last, next] = content.anchors.slice(i, i + 4);
      anchors.push({first, tagEnd, last, next});
    }
    const byIndex = new Map();
    for (const el of dom.querySelectorAll(doc, '[data-agterm-anchor]')) {
      const i = Number(dom.getAttribute(el, 'data-agterm-anchor'));
      if (Number.isInteger(i) && i >= 0 && i < anchors.length && !byIndex.has(i)) byIndex.set(i, el);
    }
    const ends = new Map();
    const walker = dom.createTreeWalker(doc, doc, NodeFilter.SHOW_COMMENT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (!n.data.startsWith(content.nonce + '-')) continue;
      const i = Number(n.data.slice(content.nonce.length + 1));
      ends.set(i, ends.has(i) ? null : n);
    }
    anchors.forEach((anchor, i) => {
      const el = byIndex.get(i);
      if (!el) return;
      let last = anchor.tagEnd;
      const end = ends.get(i);
      if (anchor.last && end && !dom.contains(el, end)) {
        let inside = true;
        for (let j = i + 1; j < anchor.next && inside; j++) inside = byIndex.has(j) && dom.contains(el, byIndex.get(j));
        if (inside) last = anchor.last;
      }
      rangeOf.set(el, {first: anchor.first, last, i});
      const key = keyOf(el);
      if (!keyEls.has(key)) keyEls.set(key, []);
      keyEls.get(key).push(el);
    });
  };
  const PAGE_ROOTS = new Set(['HTML', 'HEAD', 'BODY']);
  // the innermost visible element that covers the lines; the page's own roots always cover more than was meant
  const covering = (lines) => {
    let best = null, bestDepth = -1;
    for (const [el, r] of rangeOf) {
      if (r.first > lines[0] || r.last < lines[1] || PAGE_ROOTS.has(dom.tagName(el)) || !visible(el)) continue;
      const d = depth(el);
      if (d > bestDepth) [best, bestDepth] = [el, d];
    }
    return best;
  };
  // the element an item belongs to is settled once, so a page that reflows does not move a card to another one
  const keyOfItem = new Map();
  const slotKey = (item) => {
    if (!item.lines) return null;
    if (!keyOfItem.has(item.key)) {
      const own = item.lines.join('-');
      const el = keyEls.has(own) ? null : covering(item.lines);
      keyOfItem.set(item.key, keyEls.has(own) ? own : el && keyOf(el));
    }
    return keyOfItem.get(item.key);
  };
  const elementOf = (item) => {
    const key = item && slotKey(item);
    return key ? keyEl(key) : null;
  };
  const NAV = new Set(['P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'LI', 'TR', 'PRE', 'BLOCKQUOTE', 'FIGURE', 'DT', 'DD', 'SUMMARY', 'IMG']);
  // read on every use, since a resize can hide elements and show others
  const navEls = () => Array.from(rangeOf.keys()).filter((el) => NAV.has(dom.tagName(el)) && visible(el));

  // MARK: the look

  const outlines = new win.CSSStyleSheet(), heights = new win.CSSStyleSheet();
  Object.getOwnPropertyDescriptor(Document.prototype, 'adoptedStyleSheets').set.call(doc, [outlines, heights]);
  const themed = dom.createElement(doc, 'style');
  const canvas = document.createElement('canvas').getContext('2d', {willReadFrequently: true});
  // a canvas resolves any css color; null for a transparent one
  const isLight = (color) => {
    canvas.clearRect(0, 0, 1, 1);
    canvas.fillStyle = color;
    canvas.fillRect(0, 0, 1, 1);
    const [r, g, b, a] = canvas.getImageData(0, 0, 1, 1).data;
    return a ? (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 > 0.5 : null;
  };
  const dress = () => {
    const own = getComputedStyle(document.documentElement);
    const color = (name, fallback) => own.getPropertyValue(name).trim() || fallback;
    const outline = (name, line, tone) => `[data-agterm-${name}]{outline:${line} ${tone} !important;outline-offset:2px !important}`;
    const accent = color('--agterm-color-4', '#3d7fd9');
    // an adopted sheet, so no inline style of the page is touched
    outlines.replaceSync(outline('hover', '1px dashed', `color-mix(in srgb, ${accent} 60%, transparent)`)
      + outline('hidden', '2px dashed', color('--agterm-color-3', '#c99a1e')) + outline('cur', '1px solid', accent));
    // :where and the first place in head let every rule of the page win
    const names = ['--agterm-background', '--agterm-foreground', '--agterm-sidebar-background', ...Array.from({length: 16}, (_, i) => `--agterm-color-${i}`)];
    const values = names.map((name) => [name, color(name, '')]).filter(([, value]) => value);
    themed.textContent = values.length ? `:where(:root){${values.map(([name, value]) => `${name}:${value}`).join(';')}`
      + `;color-scheme:${own.colorScheme};color:var(--agterm-foreground)}` : '';
    const head = dom.head(doc) || dom.documentElement(doc);
    if (!themed.isConnected) head.insertBefore(themed, head.firstChild);
    // the cards take the light or dark side of the page under them
    let page = null;
    for (const el of [dom.body(doc), dom.documentElement(doc)]) if (el && page === null) page = isLight(win.getComputedStyle(el).backgroundColor);
    const panel = isLight(color('--agterm-background', 'white')), scheme = win.getComputedStyle(dom.documentElement(doc)).colorScheme;
    // with no background of its own the page shows the panel, or the plain canvas of a color scheme it asks for
    page ??= scheme === own.colorScheme ? panel : scheme !== 'dark';
    const same = page === panel;
    floats.classList.toggle('light', !same && page);
    floats.classList.toggle('dark', !same && !page);
  };

  // MARK: the boxes of cards

  const slotOf = new Map();
  const isOff = (s) => (s.classList.contains('off') || document.body.classList.contains('notes-off')) && !s.querySelector('.editor');
  const slotFor = (key) => {
    if (!key) return fileSlot;
    if (slotOf.has(key)) return slotOf.get(key);
    const s = make('slot');
    s.dataset.key = key;
    const [first, last] = key.split('-');
    s.append(make('slot-head', first === last ? `line ${first}` : `lines ${first}-${last}`));
    slotOf.set(key, s);
    return s;
  };
  // boxes can overlap, so the one clicked or jumped to comes to the front
  const raise = (s) => {
    if (!s) return;
    s.classList.remove('off');
    if (s.classList.contains('front')) return;
    for (const o of floats.querySelectorAll('.slot.front')) o.classList.remove('front');
    s.classList.add('front');
  };
  // a box behind shows a line of each card, so the click that opens it only does that, unless nothing was hidden
  const hides = (s) => !!s.querySelector('.choice, .place:not(:empty), .k-question > .mine:not(:empty), .k-remark > .mine:not(:empty), .k-change > .mine:not(:empty), .text :is(a, img, br, li, pre, tr), .text > * + *')
    || Array.from(s.querySelectorAll('.text, .k-note > .mine')).some((t) => t.scrollWidth > t.clientWidth || t.textContent.trim().includes('\n'));
  // the box that was in front folds, and that must not move the pressed one from under the pointer
  const press = (s) => {
    raise(s);
    if (s && s !== fileSlot) place(keyEl(s.dataset.key));
  };
  let opening = false;
  floats.addEventListener('pointerdown', (ev) => {
    const s = ev.target.closest('#slots .slot');
    const behind = ev.button === 0 && !!s && !s.classList.contains('front') && !s.querySelector('.editor');
    opening = behind && hides(s);
    // a touch may be starting a swipe, and a box that hides nothing could move away from its own click
    if (ev.pointerType !== 'touch' && (!behind || opening)) press(ev.target.closest('.slot'));
  });
  floats.addEventListener('click', (ev) => {
    press(ev.target.closest('.slot'));
    // a press can end without a click, and a keyboard click (detail 0) opens nothing
    if (opening && ev.detail) ev.stopPropagation();
    opening = false;
  }, true);

  const marks = new Map();
  // the boxes of elements that no scroll brings into view, such as a message a script would slide in
  const parked = new WeakSet();
  // the editor that opened out of view or outgrew it, and where it ends, measured from the top of its element
  let lifted = null;
  const inView = (r, h) => r.bottom > 0 && r.top < h;
  const isPinned = (el) => {
    for (let e = el; e; e = dom.parentElement(e)) if (/^(fixed|sticky)$/.test(win.getComputedStyle(e).position)) return true;
    return false;
  };
  // what the boxes around an element leave of it, null for nothing; clips says which kinds of overflow count
  const through = (el, clips) => {
    const whole = dom.getBoundingClientRect(el);
    let {left, right, top, bottom} = whole;
    let {position} = win.getComputedStyle(el);
    for (let e = dom.parentElement(el); e && !isRoot(e) && position !== 'fixed'; e = dom.parentElement(e)) {
      const s = win.getComputedStyle(e);
      if (position === 'absolute' && s.position === 'static') continue;
      ({position} = s);
      if (s.display === 'inline' || !(e instanceof win.HTMLElement)) continue;
      const b = dom.getBoundingClientRect(e);
      // client sizes are in the box's own pixels, which a transform scales
      const [sx, sy] = [b.width / dom.offsetWidth(e) || 0, b.height / dom.offsetHeight(e) || 0];
      const [x, y] = [b.left + dom.clientLeft(e) * sx, b.top + dom.clientTop(e) * sy];
      if (clips(s.overflowX)) [left, right] = [Math.max(left, x), Math.min(right, x + dom.clientWidth(e) * sx)];
      if (clips(s.overflowY)) [top, bottom] = [Math.max(top, y), Math.min(bottom, y + dom.clientHeight(e) * sy)];
    }
    const isCut = (from, to, size) => (size > 0 ? from >= to : from > to);
    return isCut(left, right, whole.width) || isCut(top, bottom, whole.height) ? null : {left, right, top, bottom, height: bottom - top};
  };
  const canScroll = (overflow) => /(auto|scroll)/.test(overflow);
  // the top of an element with a noted one inside says nothing about the text being read, since the room is below it
  const firstShown = (all) => Array.from(rangeOf.keys()).find((el) =>
    visible(el) && isElementShown(el) && !isPinned(el) && !all.some((o) => o !== el && dom.contains(el, o)));
  // vertical margins on inline text leave no room, so the block that shares its lines makes it
  const blockOf = (el) => {
    let e = el;
    while (win.getComputedStyle(e).display === 'inline' && keyOf(dom.parentElement(e)) === keyOf(el)) e = dom.parentElement(e);
    return e;
  };
  // the blocks whose margin the page changes for a note: a box goes under the whole block there, not under a word of it
  const roomy = new Set();
  const placeEl = (key) => {
    const el = keyEl(key), block = el && blockOf(el);
    return roomy.has(block) ? block : el;
  };
  // measure the box independently of placement to avoid a layout loop
  let noted = new Map();
  const tellHeights = (pressed) => {
    const now = new Map();
    for (const s of slots.children) {
      const el = keyEl(s.dataset.key);
      if (el && !isOff(s)) now.set(blockOf(el), s.offsetHeight);
    }
    if (now.size === noted.size && Array.from(now).every(([el, height]) => noted.get(el) === height)) return;
    // older WebKit does not keep the text in view in place by itself
    const held = pressed || firstShown([...noted.keys(), ...now.keys()]), top = held && dom.getBoundingClientRect(held).top;
    const margin = (el) => win.getComputedStyle(el).marginBottom;
    const added = Array.from(now.keys()).filter((el) => !noted.has(el)), before = added.map(margin);
    for (const el of noted.keys()) {
      if (now.has(el)) continue;
      setAttr(el, 'data-agterm-noted', false);
      roomy.delete(el);
    }
    for (const el of now.keys()) setAttr(el, 'data-agterm-noted', true);
    heights.replaceSync(Array.from(now, ([el, height]) => `[data-agterm-anchor="${rangeOf.get(el).i}"]{--agterm-note-height:${height}px}`).join(''));
    noted = now;
    added.forEach((el, i) => { if (margin(el) !== before[i]) roomy.add(el); });
    const by = held ? dom.getBoundingClientRect(held).top - top : 0;
    if (by) scrollAt(dom.parentElement(held), 0, by);
  };
  const place = (pressed) => {
    const w = floats.clientWidth, h = floats.clientHeight;
    const setTall = (s) => {
      const tall = s.classList.contains('tall');
      s.classList.toggle('tall', s.scrollHeight - (tall ? 6 : 0) > h - 16);
    };
    for (const s of slots.children) {
      s.classList.toggle('loose', !keyEl(s.dataset.key));
      setTall(s);
    }
    tellHeights(pressed);
    const below = dom.scrollHeight(dom.documentElement(doc)) - win.scrollY;
    topEl.style.top = `${8 - win.scrollY}px`;
    setTall(fileSlot);
    const fileTop = topEl.offsetTop + fileSlot.offsetTop;
    const fileBottom = fileTop + fileSlot.offsetHeight;
    const fileShown = fileSlot.offsetHeight > 0 && fileBottom > 0;
    let y = fileShown ? topEl.offsetTop + topEl.offsetHeight + 6 : 8;
    // every size and rect is read before any place is written
    const rows = Array.from(slots.children, (s) => {
      const el = placeEl(s.dataset.key);
      // scrolling brings nothing below a pinned element into view
      const floor = el && isPinned(el) ? h : Math.max(h, below);
      const left = el && through(el, canScroll);
      if (!el || (left && inView(left, h))) parked.delete(s);
      const r = left || (el && dom.getBoundingClientRect(el));
      // a box goes with its element when that is scrolled out of a part of the page, unless it is being written in
      const gone = !!el && !left && !parked.has(s) && !s.querySelector('.editor');
      s.classList.toggle('gone', gone);
      return {s, el, r, sw: s.offsetWidth, sh: s.offsetHeight, floor};
    });
    const leftOf = (r, sw) => Math.round(Math.max(8, Math.min(r.left, w - sw - 8)));
    const fits = (r, top, sh, floor) => !(inView(r, h) && top + sh > floor - 8);
    // a box that no scroll can bring in below its element goes above it, or stays inside the view when the element
    // fills it; an element out of view keeps its box under it, clipped away with it
    const alone = (r, sh, floor) => {
      const top = r.bottom + 4;
      if (fits(r, top, sh, floor)) return top;
      return r.top - 4 - sh >= 0 ? r.top - 4 - sh : Math.max(0, Math.min(top, h - sh - 8));
    };
    // boxes of nearby elements stack; when one can only fall back onto another, every box keeps its own place, so
    // stacking never leaves a worse layout than before
    const stacked = new Map(), fixed = [], placed = [], looseTop = new Map();
    const hit = (over, l, sw, t, sh) => over.find((p) => l < p.r && p.l < l + sw && t < p.b && p.t < t + sh);
    const shown = rows.filter(({s, el}) => el && !parked.has(s) && !isOff(s) && !s.classList.contains('gone'));
    // the box of the whole page scrolls with it, so a box it pushes down has no fixed lower bound
    if (fileShown) {
      const l = topEl.offsetLeft + fileSlot.offsetLeft;
      fixed.push({l, r: l + fileSlot.offsetWidth, t: fileTop, b: fileBottom, low: -Infinity});
    }
    for (const {s, el, sw, sh} of rows) {
      if (el) continue;
      // no scroll moves it into view, so it is kept there
      const top = Math.max(0, Math.min(y, h - sh - 8));
      looseTop.set(s, top);
      fixed.push({l: 8, r: 8 + sw, t: top, b: top + sh, low: top + sh});
      y += sh + 6;
    }
    // the box of a lifted editor is placed first and the rest stack around it. It goes under a fixed box only when
    // the editor stays in view there, and back to its usual place once its element is below the view
    const lift = lifted && shown.find(({s, r}) => s.contains(lifted.ed) && r.top < h);
    let liftTop = 0;
    if (lift) {
      const {s, r, sw, sh} = lift;
      const l = leftOf(r, sw);
      const end = lifted.ed.getBoundingClientRect().bottom - s.getBoundingClientRect().top;
      const home = r.top + lifted.end - Math.min(end + s.scrollTop, sh);
      liftTop = home;
      if (inView(r, h)) for (let p = hit(fixed, l, sw, liftTop, sh); p; p = hit(fixed, l, sw, liftTop, sh)) liftTop = p.b + 4;
      if (liftTop + end > h) liftTop = home;
      placed.push({l, r: l + sw, t: liftTop, b: liftTop + sh, low: -Infinity});
    }
    // a box of an element out of view keeps its place in the stack, so the stack scrolls off in one piece
    for (const {s, r, sw, sh, floor} of shown.filter((row) => row !== lift).sort((a, b) => a.r.top - b.r.top)) {
      const over = inView(r, h) ? fixed.concat(placed) : placed;
      const l = leftOf(r, sw);
      let top = r.bottom + 4;
      // the highest place scrolling can bring the box to, when a fixed box is what pushes it down
      let low = -Infinity;
      for (let p = hit(over, l, sw, top, sh); p; p = hit(over, l, sw, top, sh)) {
        top = p.b + 4;
        low = Math.max(low, p.low + 4);
      }
      // a pushed box must come whole into view by the time its element is 8px below the top
      const room = inView(r, h) ? Math.max(0, r.top - 8) : r.bottom;
      const end = Math.max(low, top - room) + sh;
      const lost = top > r.bottom + 4 && end > h && r.top < h && top + sh > 0;
      if (lost || !fits(r, top, sh, floor)) {
        let up = r.top - 4 - sh;
        for (let p = hit(over, l, sw, up, sh); p && up >= 0; p = hit(over, l, sw, up, sh)) up = p.t - 4 - sh;
        if (up >= 0) {
          top = up;
          low = -Infinity;
        } else {
          top = alone(r, sh, floor);
          if (hit(over, l, sw, top, sh)) { stacked.clear(); break; }
        }
      }
      placed.push({l, r: l + sw, t: top, b: top + sh, low: low + sh});
      stacked.set(s, top);
    }
    if (lift) stacked.set(lift.s, liftTop);
    const seen = new Set();
    for (const {s, el, r, sw, sh, floor} of rows) {
      if (!el) {
        s.style.top = `${looseTop.get(s)}px`;
        s.style.left = '8px';
        continue;
      }
      const free = stacked.has(s) ? stacked.get(s) : alone(r, sh, floor);
      s.style.top = `${Math.round(parked.has(s) ? Math.max(0, Math.min(r.bottom + 4, h - sh - 8)) : free)}px`;
      s.style.left = `${leftOf(r, sw)}px`;
      if (s.classList.contains('gone')) continue;
      let m = marks.get(s);
      if (!m) {
        m = rail.appendChild(make('mark'));
        m.addEventListener('click', () => {
          if (isOff(s)) showNotes(true);
          s.classList.toggle('off');
          schedule();
        });
        marks.set(s, m);
      }
      m.style.top = `${Math.round(r.top)}px`;
      m.style.height = `${Math.max(6, Math.round(r.height))}px`;
      // the box shows which element it is for, so the outline stands in only while the box is hidden
      const off = isOff(s);
      m.classList.toggle('off', off);
      const own = keyEl(s.dataset.key);
      if (dom.hasAttribute(own, 'data-agterm-hidden') !== off) setAttr(own, 'data-agterm-hidden', off);
      seen.add(s);
    }
    for (const [s, m] of marks) {
      if (seen.has(s)) continue;
      m.remove();
      marks.delete(s);
    }
  };
  let queued = false;
  const schedule = () => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; place(); });
  };

  // MARK: scrolling to a card

  // a box that scrolls on its own, or never moves with the page, is scrolled to what is past its edge
  const scrollBox = (box, node) => {
    place();
    const r = node.getBoundingClientRect(), v = box.getBoundingClientRect();
    const top = v.top + (box === fileSlot && box.classList.contains('tall') ? box.firstChild.offsetHeight : 0);
    if (r.top < top + 3 || r.height > v.bottom - top - 6) box.scrollTop += r.top - top - 3;
    else if (r.bottom > v.bottom - 3) box.scrollTop += r.bottom - v.bottom + 3;
  };
  const pinnedAt = (x, y) => {
    let el = dom.elementFromPoint(doc, x, y);
    while (el && !/^(fixed|sticky)$/.test(win.getComputedStyle(el).position)) el = dom.parentElement(el);
    return el;
  };
  // coverOf is the header pinned over the top of an element, or the bar pinned over its foot, null for none
  const coverOf = (el, foot) => {
    const r = through(el, canScroll), h = frame.clientHeight;
    const over = r && pinnedAt(Math.max(0, r.left) + Math.min(8, (r.right - r.left) / 2), foot ? Math.min(h, r.bottom) - 1 : Math.max(0, r.top) + 1);
    if (!over || dom.contains(el, over)) return null;
    // a column pinned sideways covers nothing that scrolling up or down brings out
    const s = win.getComputedStyle(over), o = dom.getBoundingClientRect(over);
    const isFoot = s.position === 'fixed' ? o.top > h - o.bottom : s.top === 'auto' && s.bottom !== 'auto';
    return isFoot === foot && (isFoot || s.top !== 'auto') ? over : null;
  };
  const uncover = (el) => {
    if (isPinned(el)) return;
    // each time one of the box around it, then one of the page; the top goes last, since it counts more
    for (const foot of [true, true, false, false]) {
      const over = coverOf(el, foot);
      if (!over) continue;
      const r = dom.getBoundingClientRect(el), o = dom.getBoundingClientRect(over);
      const by = foot ? r.bottom - o.top : r.top - o.bottom;
      if (Math.abs(by) > frame.clientHeight / 2 || (foot && r.height > frame.clientHeight / 2)) continue;
      let from = el;
      while (!dom.contains(from, over)) from = dom.parentElement(from);
      scrollAt(from, 0, by);
    }
  };
  const bring = (el, block) => {
    // instant, since the rects are read right after it, even on a page that scrolls smoothly
    dom.scrollIntoView(el, {block, behavior: 'instant'});
    uncover(el);
  };
  const showAt = (node) => {
    const s = node.closest('.slot');
    if (!s) return;
    raise(s);
    // the box that was in front folds, and where the page leaves room that moves the element
    place();
    const el = s.dataset.key && placeEl(s.dataset.key);
    if (!el) {
      if (s === fileSlot) win.scrollTo({top: 0, behavior: 'instant'});
      return scrollBox(s, node);
    }
    bring(el, 'nearest');
    place();
    const v = floats.getBoundingClientRect(), b = s.getBoundingClientRect();
    const isGone = s.classList.contains('gone');
    if (isGone || (!inView(dom.getBoundingClientRect(el), v.height) && (b.top < v.top || b.bottom > v.bottom))) parked.add(s);
    if (parked.has(s)) {
      place();
      if (s.classList.contains('tall')) scrollBox(s, node);
      return;
    }
    // the box hangs below its element, so it can end past the view: scroll it in, never past the element's top
    const over = s.getBoundingClientRect().bottom - v.bottom + 8;
    const room = dom.getBoundingClientRect(el).top - 8;
    if (over > 0 && room > 0) {
      win.scrollBy({top: Math.min(over, room), behavior: 'instant'});
      uncover(el);
      place();
    }
    if (s.classList.contains('tall')) scrollBox(s, node);
  };
  const reveal = (node) => {
    showAt(node);
    const s = node.closest('.slot');
    if (!s || s === fileSlot) return;
    // under an element as tall as the view a box shows only once the element's top is scrolled off
    const r = node.getBoundingClientRect(), v = floats.getBoundingClientRect();
    const by = Math.min(r.bottom, s.getBoundingClientRect().bottom) - v.bottom + 8;
    const room = r.top - v.top - 8;
    if (by <= 0 || room <= 0) return;
    win.scrollBy({top: Math.min(by, room), behavior: 'instant'});
    place();
  };
  const lift = (ed, el) => {
    lifted = {ed, end: floats.clientHeight - 8 - dom.getBoundingClientRect(el).top};
    place();
  };

  // MARK: the pointer

  const under = (at) => {
    const r = frame.getBoundingClientRect();
    return dom.elementFromPoint(doc, at.clientX - r.left, at.clientY - r.top);
  };
  const hitAt = (ev) => {
    let el = under(ev);
    while (el && !rangeOf.has(el)) el = dom.parentElement(el);
    return el && !PAGE_ROOTS.has(dom.tagName(el)) ? el : null;
  };
  const linkAt = (ev) => {
    let el = under(ev);
    while (el && dom.localName(el) !== 'a') el = dom.parentElement(el);
    // an svg link may carry its address only as the older xlink:href
    return el && (dom.getAttribute(el, 'href') ?? dom.getAttributeNS(el, 'http://www.w3.org/1999/xlink', 'href'));
  };
  let hover = null;
  const setHover = (el) => {
    if (el === hover) return;
    if (hover) setAttr(hover, 'data-agterm-hover', false);
    hover = el;
    if (hover) setAttr(hover, 'data-agterm-hover', true);
  };
  let press = null, edge = 0;
  const caretAt = (ev) => {
    const r = frame.getBoundingClientRect();
    const inside = (at, size) => Math.max(0, Math.min(at, size - 1));
    return dom.caretRangeFromPoint(doc, inside(ev.clientX - r.left, r.width), inside(ev.clientY - r.top, r.height));
  };
  const extend = () => {
    const {from} = press, to = from && caretAt(press.at);
    if (to) selection.setBaseAndExtent(from.startContainer, from.startOffset, to.startContainer, to.startOffset);
  };
  // a drag held past the top or the bottom scrolls what it began in, as the browser does for its own
  const follow = () => {
    edge = 0;
    if (!press?.held) return;
    const r = frame.getBoundingClientRect(), y = press.at.clientY;
    // the last pixels count as past the bottom, since in full screen the pointer gets no further
    const past = Math.min(0, y - r.top) + Math.max(0, y - r.bottom + 4);
    if (past && scrollAt(press.el, 0, Math.sign(past) * Math.min(5 + Math.abs(past) / 4, 20))) edge = requestAnimationFrame(follow);
    extend();
  };
  if (!touch) {
    cap.addEventListener('mousemove', (ev) => setHover(press?.held && press.moved ? null : hitAt(ev)));
    cap.addEventListener('mouseleave', () => setHover(null));
    // the drag selects in the frame, so none starts here; a press still takes the keyboard from an open editor
    cap.addEventListener('mousedown', (ev) => {
      ev.preventDefault();
      document.activeElement.blur();
    });
    document.addEventListener('pointerdown', (ev) => {
      press = null;
      if (ev.button !== 0 || ev.ctrlKey) return;
      selection.removeAllRanges();
      if (ev.target !== cap) return;
      getSelection().removeAllRanges();
      press = {x: ev.clientX, y: ev.clientY, at: ev, from: caretAt(ev), el: under(ev), held: true, moved: false};
      cap.setPointerCapture(ev.pointerId);
    });
    cap.addEventListener('pointermove', (ev) => {
      if (!press?.held) return;
      press.moved ||= Math.hypot(ev.clientX - press.x, ev.clientY - press.y) > 3;
      press.at = ev;
      if (!press.moved) return;
      if (edge) extend(); else follow();
    });
    cap.addEventListener('lostpointercapture', () => {
      if (!press) return;
      press.held = false;
      const text = press.moved && String(selection);
      if (text) send('selected', {text});
    });
    // the keyboard stays out of the frame, so the browser has nothing of its own to copy;
    // a taken beforecopy is what enables Copy in the menu
    for (const type of ['beforecopy', 'copy']) document.addEventListener(type, (ev) => {
      const text = String(selection);
      if (!text || String(getSelection()) || document.activeElement.matches('textarea, input')) return;
      if (type === 'copy') ev.clipboardData.setData('text/plain', text);
      ev.preventDefault();
    });
  }
  const target = (el) => ({lines: [rangeOf.get(el).first, rangeOf.get(el).last]});
  cap.addEventListener('click', (ev) => {
    if (press?.moved) return;
    if (ev.metaKey) {
      const url = linkAt(ev);
      if (url) send('open', {url});
      return;
    }
    const el = hitAt(ev);
    if (!el) return;
    if (!editor()) setStop({el}, false);
    write(target(el));
  });

  const scrolled = (el, dx, dy) => {
    const s = win.getComputedStyle(el);
    const by = (overflow, d) => (canScroll(overflow) ? d : 0);
    const [left, top] = [dom.scrollLeft(el), dom.scrollTop(el)];
    dom.scrollBy(el, {left: by(s.overflowX, dx), top: by(s.overflowY, dy), behavior: 'instant'});
    return dom.scrollLeft(el) !== left || dom.scrollTop(el) !== top;
  };
  // the window scrolls for html, and for a body whose overflow html passes on to it
  const isRoot = (el) => {
    const root = dom.documentElement(doc);
    return el === root || (el === dom.body(doc) && win.getComputedStyle(root).overflow === 'visible');
  };
  // an editor and a tall box keep the scroll they still have room for, so the page moves only past their edge
  const ownScroll = (node, dy) => {
    const roomIn = (el) => (dy > 0 ? el.scrollTop + el.clientHeight < el.scrollHeight - 1 : el.scrollTop > 0);
    const area = node.closest('textarea');
    if (area && roomIn(area)) return true;
    const tall = node.closest('.slot.tall');
    return !!(tall && dy && roomIn(tall));
  };
  const scrollAt = (start, dx, dy) => {
    let el = start;
    while (el && (isRoot(el) || !scrolled(el, dx, dy))) el = dom.parentElement(el);
    const [x, y] = [win.scrollX, win.scrollY];
    if (!el) win.scrollBy({left: dx, top: dy, behavior: 'instant'});
    schedule();
    return !!el || win.scrollX !== x || win.scrollY !== y;
  };
  pane.addEventListener('wheel', (ev) => {
    if (ownScroll(ev.target, ev.deltaY)) return;
    ev.preventDefault();
    const unit = ev.deltaMode === 1 ? 40 : ev.deltaMode === 2 ? frame.clientHeight : 1;
    scrollAt(under(ev), ev.deltaX * unit, ev.deltaY * unit);
  }, {passive: false});
  // the layer over the frame keeps a finger from the page's own scrolling, so the swipe is carried over, with the
  // glide a native one ends in
  let swipe = null, swiped = false, glide = 0;
  const stopGlide = () => {
    cancelAnimationFrame(glide);
    glide = 0;
  };
  pane.addEventListener('pointerdown', () => { swiped = false; }, true);
  pane.addEventListener('touchstart', (ev) => {
    // a finger that stops a glide is no tap
    swiped = glide !== 0;
    stopGlide();
    const t = ev.touches[0];
    // the element under the start point stays the swipe's own, as native scrolling latches to where it began
    swipe = ev.touches.length === 1 ? {x: t.clientX, y: t.clientY, lastX: t.clientX, lastY: t.clientY, el: under(t), at: ev.timeStamp, speed: 0} : null;
  }, {passive: true});
  pane.addEventListener('touchmove', (ev) => {
    if (!swipe || ev.touches.length !== 1) return;
    const t = ev.touches[0];
    const dx = swipe.lastX - t.clientX, dy = swipe.lastY - t.clientY;
    if (!swipe.moving && Math.hypot(t.clientX - swipe.x, t.clientY - swipe.y) < 8) return;
    if (!swipe.moving && ownScroll(ev.target, dy)) { swipe = null; return; }
    // a finger drifts sideways, so the swipe keeps the axis it started on, and a sideways start over nothing that
    // scrolls sideways turns vertical, as native scrolling does
    const first = !swipe.moving;
    if (first) swipe.vertical = Math.abs(t.clientY - swipe.y) >= Math.abs(t.clientX - swipe.x);
    swipe.moving = swiped = true;
    ev.preventDefault();
    [swipe.lastX, swipe.lastY] = [t.clientX, t.clientY];
    const gap = Math.max(1, ev.timeStamp - swipe.at);
    swipe.at = ev.timeStamp;
    swipe.speed = 0.6 * ((swipe.vertical ? dy : dx) / gap) + 0.4 * swipe.speed;
    if (swipe.vertical) return void scrollAt(swipe.el, 0, dy);
    if (scrollAt(swipe.el, dx, 0) || !first) return;
    swipe.vertical = true;
    scrollAt(swipe.el, 0, dy);
  }, {passive: false});
  pane.addEventListener('touchend', (ev) => {
    const {moving, vertical, el, at} = swipe || {};
    let speed = swipe?.speed || 0;
    swipe = null;
    if (!moving || ev.timeStamp - at > 80 || Math.abs(speed) < 0.1) return;
    let last = performance.now();
    const roll = (now) => {
      const gap = now - last;
      last = now;
      const by = speed * gap;
      speed *= 0.998 ** gap;
      glide = Math.abs(speed) > 0.02 && scrollAt(el, vertical ? 0 : by, vertical ? by : 0) ? requestAnimationFrame(roll) : 0;
    };
    glide = requestAnimationFrame(roll);
  });
  pane.addEventListener('touchcancel', () => { swipe = null; swiped = false; });
  pane.addEventListener('click', (ev) => {
    // a moved touch may end without a click, so the flag can outlive it; a keyboard click (detail 0) is never its own
    const drop = swiped && ev.detail;
    swiped = false;
    if (!drop) return;
    ev.stopPropagation();
    ev.preventDefault();
  }, true);

  // MARK: what the shared part asks

  const isElementShown = (el) => {
    const r = through(el, (overflow) => overflow !== 'visible');
    return !!r && Math.max(0, r.left) < Math.min(frame.clientWidth, r.right) && Math.max(0, r.top) < Math.min(frame.clientHeight, r.bottom);
  };
  const elementOfStop = (el) => (isItem(el) ? elementOf(drawn.get(el.dataset.key)?.item) : el);
  // the block a card follows: its own element, the last block inside that, or the one before it
  const before = (els, el) => els.findLast((e) => dom.contains(el, e) || rangeOf.get(e).i < rangeOf.get(el).i) || null;
  const order = (cards = items()) => {
    const els = navEls();
    const after = new Map([null, ...els].map((el) => [el, []]));
    if (!document.body.classList.contains('notes-off')) {
      for (const el of cards) {
        const own = elementOfStop(el);
        after.get(own ? before(els, own) : null).push(el);
      }
    }
    return Array.from(after, ([el, cards]) => (el ? [el, ...cards] : cards)).flat();
  };
  let turned = null;
  // the part the page keys turn when the page itself does not scroll: the one with the current line, the last one
  // turned, or the largest
  const partToTurn = () => {
    const root = dom.documentElement(doc);
    if (dom.scrollHeight(root) > dom.clientHeight(root) + 1) return null;
    const turns = (el) => !isRoot(el) && canScroll(win.getComputedStyle(el).overflowY) && dom.scrollHeight(el) > dom.clientHeight(el) + 1;
    for (let el = stop?.el && elementOfStop(stop.el); el; el = dom.parentElement(el)) if (turns(el)) return el;
    if (turned && turns(turned) && isElementShown(turned)) return turned;
    const area = (el) => dom.clientWidth(el) * dom.clientHeight(el);
    return Array.from(dom.querySelectorAll(doc, 'body, body *')).filter(turns).reduce((best, el) => (!best || area(el) > area(best) ? el : best), null);
  };
  let marked = null;
  const headings = () => navEls().filter((el) => /^H[1-6]$/.test(dom.tagName(el)));

  mapAnchors();
  dress();
  for (const el of dom.querySelectorAll(doc, 'details')) {
    // opening one of a named group closes the others
    dom.removeAttribute(el, 'name');
    dom.setAttribute(el, 'open', '');
  }
  new MutationObserver(schedule).observe(floats, {childList: true, subtree: true, attributeFilter: ['class']});
  const resized = new ResizeObserver(schedule);
  for (const el of [floats, topEl, dom.documentElement(doc)]) resized.observe(el);
  dom.fonts(doc).ready.then(schedule);
  // the keyboard of a phone covers the lower part of the page instead of resizing it
  const fitScreen = () => {
    document.body.style.height = `${visualViewport.height}px`;
    const shift = visibleShift();
    document.body.style.transform = shift ? `translateY(${shift}px)` : '';
  };
  visualViewport.addEventListener('resize', fitScreen);
  visualViewport.addEventListener('scroll', fitScreen);
  fitScreen();

  return {
    lineOf: elementOf,
    isExact: (item) => !!elementOf(item),
    lines: navEls,
    stops: () => order(items().filter((el) => !el.classList.contains('k-note'))),
    order,
    holds: () => true,
    uncover() {},
    // an inline element is no stop of its own, so the keys go on from the block that holds it
    near: (all, el, by) => {
      for (let e = elementOfStop(el); e; e = dom.parentElement(e)) if (all.includes(e)) return all.indexOf(e) + (isItem(el) && by < 0 ? 1 : 0);
      const own = elementOfStop(el);
      const at = own ? all.indexOf(before(navEls(), own)) : -1;
      return by > 0 ? at : at + 1;
    },
    isShown: (el) => (isItem(el) ? !isOff(el.closest('.slot')) && !el.closest('.slot.gone') && inView(el.getBoundingClientRect(), innerHeight) : visible(el) && isElementShown(el)),
    target,
    fileTarget: () => ({file: 0}),
    unmark() {
      if (marked) setAttr(marked, 'data-agterm-cur', false);
      marked = null;
      for (const el of floats.querySelectorAll('.cur')) el.classList.remove('cur');
    },
    mark(el) {
      if (isItem(el)) {
        el.classList.add('cur');
        raise(el.closest('.slot'));
      }
      marked = elementOfStop(el);
      if (marked) setAttr(marked, 'data-agterm-cur', true);
      schedule();
    },
    put(all) {
      const wanted = new Map();
      for (const d of all) {
        const s = slotFor(slotKey(d.item));
        if (!wanted.has(s)) wanted.set(s, []);
        wanted.get(s).push(d.el);
      }
      let last = null;
      for (const [s, els] of wanted) {
        els.forEach((el, i) => { if (s.children[i + 1] !== el) s.insertBefore(el, s.children[i + 1] || null); });
        if (s === fileSlot) continue;
        const next = last ? last.nextElementSibling : slots.firstElementChild;
        if (next !== s) slots.insertBefore(s, next);
        last = s;
      }
      fileSlot.hidden = !wanted.has(fileSlot);
      for (const [key, s] of slotOf) {
        if (wanted.has(s)) continue;
        const el = keyEl(key);
        if (el) setAttr(el, 'data-agterm-hidden', false);
        s.remove();
        slotOf.delete(key);
      }
    },
    remove(d) {
      d.el.remove();
      keyOfItem.delete(d.item.key);
    },
    relayout: schedule,
    reveal(el, choice) {
      if (isItem(el)) return reveal(choice || el);
      bring(el, 'nearest');
      schedule();
    },
    revealEditor(ed) {
      place();
      const s = ed.closest('.slot');
      const el = s.dataset.key && placeEl(s.dataset.key);
      if (lifted?.ed !== ed) showAt(ed);
      const past = ed.getBoundingClientRect().bottom - s.getBoundingClientRect().bottom + 3;
      if (past > 0) {
        s.scrollTop += past;
        place();
      }
      const r = ed.getBoundingClientRect(), v = floats.getBoundingClientRect();
      if (el && (r.top < v.top || r.bottom > v.bottom)) lift(ed, el);
    },
    page(by) {
      turned = partToTurn();
      const part = turned || dom.documentElement(doc), height = turned ? dom.clientHeight(turned) : frame.clientHeight;
      const at = () => (turned ? dom.scrollTop(turned) : win.scrollY), before = at();
      const move = {top: Number.isFinite(by) ? by * height * 0.9 : Math.sign(by) * dom.scrollHeight(part), behavior: 'instant'};
      if (turned) dom.scrollBy(turned, move); else win.scrollBy(move);
      schedule();
      return at() !== before;
    },
    // a pinned menu stays as the text turns, so its lines are not the ones being read
    isRead: (el) => (turned ? dom.contains(turned, el) : !isPinned(el)),
    isCovered: (el) => !!(coverOf(el, false) || coverOf(el, true)),
    parts: () => headings().map((el) => ({el, text: dom.textContent(el).replace(/\s+/g, ' ').trim(), label: ''})),
    currentPart: () => {
      const header = pinnedAt(frame.clientWidth / 2, 1), from = header ? dom.getBoundingClientRect(header).bottom : 0;
      return headings().findLastIndex((el) => dom.getBoundingClientRect(el).top < from + 40);
    },
    goPart(part) {
      bring(part.el, 'start');
      setStop({el: part.el}, false);
      schedule();
    },
    theme() {
      dress();
      schedule();
    },
  };
};
