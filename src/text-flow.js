// Flows HTML (from markdown.mjs) through a chain of fixed-size boxes. Runs in the page.
//
// Two strategies decide where a box's content ends:
//   "measure": lay the content out normally and find the first line below the box bottom,
//              then apply orphan, widow, and keep-with-next rules in JavaScript.
//   "columns": make the box a multi-column container of the same size and let the browser's
//              fragmentation engine break the content; the break is the first character
//              that lands outside the box: in an overflow column, or below it. CSS
//              orphans/widows/break-* rules apply.
// Both then split the DOM at that character with Range.extractContents(), which clones
// partially selected ancestors, so inline formatting and list structure carry over.
export const flow = (() => {
  const EPS = 0.5;
  const BLOCKS = 'p,li,h1,h2,h3,h4,h5,h6';
  // Blocks that stay with the one after them: headings, and whatever a template marks in a composed text.
  const KEEP_NEXT = 'h1,h2,h3,h4,h5,h6,[data-keep-next]';
  const range = document.createRange();
  const isBlank = (node) => node.nodeType === Node.TEXT_NODE && !/\S/.test(node.data);

  function textIndex(root) {
    const nodes = [];
    const starts = [];
    let total = 0;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      nodes.push(node);
      starts.push(total);
      total += node.data.length;
    }
    return { nodes, starts, total };
  }

  function locate(index, i) {
    let lo = 0;
    let hi = index.nodes.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (index.starts[mid] <= i) lo = mid; else hi = mid - 1;
    }
    return { node: index.nodes[lo], offset: i - index.starts[lo] };
  }

  const indexOf = (index, node) => index.starts[index.nodes.indexOf(node)];

  // Rectangle of the first visible character at or after i; collapsed whitespace has none.
  function charRect(index, i) {
    for (let j = i; j < Math.min(index.total, i + 400); j++) {
      const { node, offset } = locate(index, j);
      range.setStart(node, offset);
      range.setEnd(node, offset + 1);
      const rects = range.getClientRects();
      if (rects.length && rects[0].height > 0) return rects[0];
    }
    return null;
  }

  // Smallest character index whose rectangle satisfies the predicate (monotonic in document order).
  function firstMatching(index, predicate) {
    let lo = 0;
    let hi = index.total;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (predicate(charRect(index, mid))) hi = mid; else lo = mid + 1;
    }
    return lo;
  }

  // Groups client rects of a range into lines; returns line tops.
  function lineTops(startNode, startOffset, endNode, endOffset) {
    const r = document.createRange();
    r.setStart(startNode, startOffset);
    r.setEnd(endNode, endOffset);
    const rects = [...r.getClientRects()].filter((rect) => rect.height > 0).sort((a, b) => a.top - b.top);
    const tops = [];
    let bottom = -Infinity;
    for (const rect of rects) {
      if (rect.top >= bottom - 2) tops.push(rect.top);
      bottom = Math.max(bottom, rect.bottom);
    }
    return tops;
  }

  function firstText(element) {
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, {
      acceptNode: (node) => (isBlank(node) ? NodeFilter.FILTER_SKIP : NodeFilter.FILTER_ACCEPT),
    });
    return walker.nextNode();
  }

  const firstMeaningfulChild = (parent) => [...parent.childNodes].find((child) => !isBlank(child));

  function previousMeaningfulSibling(node) {
    for (let sibling = node.previousSibling; sibling; sibling = sibling.previousSibling) {
      if (!isBlank(sibling)) return sibling;
    }
    return null;
  }

  // Moves the split point up the tree while it sits at the start of its ancestors,
  // so that whole elements move instead of leaving empty shells behind.
  function splitPoint(root, index, p) {
    const { node, offset } = locate(index, p);
    if (isBlank(node)) return { before: node };
    if (offset > 0) return { node, offset };
    let element = node;
    while (element.parentNode !== root && firstMeaningfulChild(element.parentNode) === element) {
      element = element.parentNode;
    }
    return { before: element };
  }

  function hasContent(fragment) {
    return /\S/.test(fragment.textContent) || fragment.querySelector?.('hr,br');
  }

  function markContinuations(root, after) {
    const before = new Map();
    for (const element of root.querySelectorAll('[data-s]')) before.set(`${element.tagName}:${element.dataset.s}`, element);
    for (const element of after.querySelectorAll('[data-s]')) {
      const original = before.get(`${element.tagName}:${element.dataset.s}`);
      if (!original) continue;
      element.classList.add('cont');
      original.classList.add('split');
      if (element.tagName === 'OL') {
        const start = Number(original.getAttribute('start') ?? 1);
        const count = original.querySelectorAll(':scope > li').length;
        const first = element.querySelector(':scope > li');
        const continued = first && before.has(`LI:${first.dataset.s}`);
        element.setAttribute('start', String(start + count - (continued ? 1 : 0)));
      }
    }
  }

  function pruneTrailing(root) {
    while (root.lastChild && (isBlank(root.lastChild) ||
      (root.lastChild.nodeType === Node.ELEMENT_NODE && !/\S/.test(root.lastChild.textContent) && !root.lastChild.matches('hr')))) {
      root.lastChild.remove();
    }
  }

  function splitAt(root, index, p) {
    const point = splitPoint(root, index, p);
    const r = document.createRange();
    if (point.before) r.setStartBefore(point.before); else r.setStart(point.node, point.offset);
    r.setEnd(root, root.childNodes.length);
    const after = r.extractContents();
    markContinuations(root, after);
    pruneTrailing(root);
    return hasContent(after) ? after : null;
  }

  // ---- strategy "measure" ----

  function lineCount(block) {
    const start = firstText(block);
    const end = block.lastChild;
    if (!start || !end) return 0;
    return lineTops(start, 0, end, end.nodeType === Node.TEXT_NODE ? end.data.length : end.childNodes.length).length;
  }

  // Rectangle of exactly character i, or null for whitespace and invisible characters.
  function exactRect(index, i) {
    const { node, offset } = locate(index, i);
    if (!/\S/.test(node.data[offset] ?? '')) return null;
    range.setStart(node, offset);
    range.setEnd(node, offset + 1);
    const rect = range.getClientRects()[0];
    return rect && rect.height > 0 ? rect : null;
  }

  // Index of the first character on the line that ends just before p.
  function lineStartBefore(index, p) {
    let i = p - 1;
    let rect = null;
    while (i >= 0 && !(rect = exactRect(index, i))) i--;
    if (i < 0) return 0;
    let start = i;
    for (let j = i - 1; j >= 0; j--) {
      const r = exactRect(index, j);
      if (!r) continue;
      if (Math.abs(r.top - rect.top) > 2 || r.left > rect.left + 1) break;
      start = j;
    }
    return start;
  }

  function blockOf(box, index, p) {
    if (p >= index.total) return null;
    const { node } = locate(index, p);
    const block = node.parentElement?.closest(BLOCKS);
    if (!block || !box.contains(block)) return null;
    const start = firstText(block);
    return { block, start, blockStart: indexOf(index, start) };
  }

  // Keep-with-next for a break before `anchor`, starting at `start`: the break moves before any kept siblings that end
  // there, and climbs out of wrapper elements when the run reaches a wrapper's start. A kept block is kept by the one
  // before it in turn: a date above a title, or a heading above a subheading.
  function keepWithNext(box, index, anchor, start) {
    let p = start;
    for (let current = anchor; current && current !== box; current = current.parentElement) {
      let first = current;
      for (let previous = previousMeaningfulSibling(current); previous?.matches?.(KEEP_NEXT); previous = previousMeaningfulSibling(previous)) {
        first = previous;
        const text = firstText(previous);
        // Empty or decorative kept elements have no text index of their own; keep walking past them so they neither
        // strand a following heading nor break the run.
        if (!text) continue;
        const kept = indexOf(index, text);
        // Kept blocks that begin the box cannot move on, so they stay, and stay together.
        if (!(kept > 0)) return start;
        p = kept;
      }
      if (!current.parentNode || firstMeaningfulChild(current.parentNode) !== first) break;
    }
    return p;
  }

  // Orphans and keep-with-next, applied to a candidate break p.
  function applyRules(box, index, p) {
    if (p >= index.total) return p;
    // An element a template marked stays whole, like the heading it stands for, unless it begins the box.
    let kept = null;
    for (let node = locate(index, p).node.parentElement; node && node !== box; node = node.parentElement) {
      if (node.matches('[data-keep-next]')) kept = node;
    }
    if (kept) {
      const text = firstText(kept);
      const start = text ? indexOf(index, text) : 0;
      return start > 0 ? keepWithNext(box, index, kept, start) : p;
    }
    const info = blockOf(box, index, p);
    if (!info) {
      const { node, offset } = locate(index, p);
      if (offset > 0) return p;
      let anchor = node;
      while (anchor.parentNode && anchor.parentNode !== box && firstMeaningfulChild(anchor.parentNode) === anchor) anchor = anchor.parentNode;
      return anchor.parentNode ? keepWithNext(box, index, anchor, p) : p;
    }
    let atStart = p <= info.blockStart;
    if (!atStart) {
      const { node, offset } = locate(index, p);
      if (lineTops(info.start, 0, node, offset).length < 2) {
        p = info.blockStart;
        atStart = true;
      }
    }
    if (atStart) p = keepWithNext(box, index, info.block, p);
    return p;
  }

  // Lays out the continued block at the next box's column width to count its lines there.
  function widowCheck(box, after, nextBox) {
    const cont = after.querySelector('p.cont, li.cont');
    if (!cont || !cont.contains(firstText(after))) return null;
    const original = box.querySelector(`${cont.tagName}.split[data-s="${cont.dataset.s}"]`);
    if (!original) return null;
    let top = cont;
    while (top.parentNode !== after) top = top.parentNode;
    const columns = Number(nextBox.dataset.columns ?? 1);
    const gap = parseFloat(getComputedStyle(nextBox).columnGap) || 0;
    const probe = nextBox.cloneNode(false);
    probe.removeAttribute('id');
    Object.assign(probe.style, {
      position: 'absolute', left: '-10000px', top: '0', right: 'auto', bottom: 'auto',
      visibility: 'hidden', height: 'auto', width: `${(nextBox.clientWidth - gap * (columns - 1)) / columns}px`,
      columnCount: '1',
    });
    probe.append(top.cloneNode(true));
    nextBox.parentElement.append(probe);
    const linesAfter = lineCount(probe.querySelector(`${cont.tagName}.cont[data-s="${cont.dataset.s}"]`));
    probe.remove();
    return { linesBefore: lineCount(original), linesAfter };
  }

  // ---- candidate breaks ----

  // "measure": first character whose glyph box extends below the box.
  function measureBreak(box, index) {
    const limit = box.getBoundingClientRect().top + box.clientHeight + EPS;
    const p = firstMatching(index, (rect) => !rect || rect.bottom > limit);
    return p >= index.total ? null : p;
  }

  // The box's content area in client coordinates, and whether a rectangle lies outside it. Content flows down and
  // then along the inline direction (into overflow columns), so for a right-to-left box overflow is to the left.
  // Horizontal overhang allows the same 1 px slack as scrollWidth > clientWidth + 1 so sub-pixel italic overhang
  // does not trip a false positive when WebKit opens a phantom overflow column.
  function contentArea(box) {
    const rect = box.getBoundingClientRect();
    const left = rect.left + box.clientLeft;
    const top = rect.top + box.clientTop;
    return { left, top, right: left + box.clientWidth, bottom: top + box.clientHeight, rtl: getComputedStyle(box).direction === 'rtl' };
  }
  const outside = (area, rect, vertical, horizontal) => !!rect && (
    (vertical && rect.bottom > area.bottom + EPS) ||
    (horizontal && (area.rtl
      ? rect.right < area.left - EPS || rect.left < area.left - 1
      : rect.left > area.right + EPS || rect.right > area.right + 1))
  );

  // Fallback scan when binary search misses: a non-wrapping line in the middle of a box breaks monotonicity when
  // fitting text follows it, and a character straddling the edge fails rect.left > area.right + EPS.
  function firstOutside(index, area, vertical, horizontal) {
    for (let n = 0; n < index.nodes.length; n++) {
      const node = index.nodes[n];
      if (!/\S/.test(node.data)) continue;
      range.selectNodeContents(node);
      if (![...range.getClientRects()].some((r) => r.width > 0 && r.height > 0 && outside(area, r, vertical, horizontal))) continue;
      for (let offset = 0; offset < node.data.length; offset++) {
        if (!/\S/.test(node.data[offset])) continue;
        range.setStart(node, offset);
        range.setEnd(node, offset + 1);
        const r = range.getClientRects()[0];
        if (r && r.height > 0 && outside(area, r, vertical, horizontal)) return index.starts[n] + offset;
      }
    }
    return null;
  }

  // "columns": first character the browser placed outside the box: in an overflow column, or below the box (WebKit lays
  // what follows a head that spans the columns out in a row of columns under it).
  function columnsBreak(box, index) {
    const area = contentArea(box);
    const vertical = box.scrollHeight > box.clientHeight + 1;
    const horizontal = box.scrollWidth > box.clientWidth + 1;
    const p = firstMatching(index, (rect) => !rect ||
      (vertical && rect.bottom > area.bottom + EPS) ||
      (horizontal && (area.rtl ? rect.right < area.left - EPS : rect.left > area.right + EPS)));
    if (p < index.total) return p;
    return firstOutside(index, area, vertical, horizontal);
  }

  // Whether any of the box's content shows outside it on an axis that actually scrolled: a line of text (one rectangle
  // per line, so a line that does not wrap counts), or an element's border box (a picture, a rule, a block whose
  // padding or border spills). Margins and empty overflow columns have no rectangles.
  function contentOutside(box, vertical, horizontal) {
    const area = contentArea(box);
    const visible = (r) => r.width > 0 && r.height > 0 && outside(area, r, vertical, horizontal);
    const walker = document.createTreeWalker(box, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.nodeType === Node.TEXT_NODE) {
        if (!/\S/.test(node.data)) continue;
        range.selectNodeContents(node);
        if ([...range.getClientRects()].some(visible)) return true;
      } else if ([...node.getClientRects()].some(visible)) return true;
    }
    return false;
  }

  // Overflow by the scroll size, which is cheap, confirmed for "columns" by where the content is: WebKit opens an empty
  // overflow column for the bottom margin of the last block, or after a head that spans the columns, so its scroll size
  // says the box overflows when every line is in it.
  function overflows(box, strategy) {
    const vertical = box.scrollHeight > box.clientHeight + 1;
    const horizontal = strategy === 'columns' && box.scrollWidth > box.clientWidth + 1;
    if (!vertical && !horizontal) return false;
    return strategy !== 'columns' || contentOutside(box, vertical, horizontal);
  }

  function fill(box, queue, strategy) {
    while (queue.firstChild && !overflows(box, strategy)) box.append(queue.firstChild);
    // One more block so that keep-with-next can look ahead.
    if (queue.firstChild) box.append(queue.firstChild);
  }

  function flowBox(box, queue, strategy, nextBox, band) {
    box.replaceChildren();
    // The band a head opening the box's first rectangle takes, reserved here by an empty spanner so the text of
    // this rectangle starts level with the text there. It holds no text, so it is never split or flowed.
    if (band?.spacer) {
      const spacer = document.createElement('div');
      spacer.dataset.levelSpacer = '';
      spacer.setAttribute('aria-hidden', 'true');
      spacer.style.cssText = `column-span:all;height:${band.spacer}px;margin:0;padding:0;border:0`;
      box.append(spacer);
    }
    if (strategy === 'columns') {
      const columns = Number(box.dataset.columns ?? 1);
      Object.assign(box.style, { columnCount: String(columns), columnFill: 'auto', overflow: 'hidden' });
    }
    fill(box, queue, strategy);
    if (band?.grow) growHead(box, band.grow);
    if (!overflows(box, strategy)) return { retries: 0 };

    const snapshot = [...box.childNodes].map((node) => node.cloneNode(true));
    let index = textIndex(box);
    let p = strategy === 'columns' ? columnsBreak(box, index) : measureBreak(box, index);
    if (p === null) {
      queue.prepend(...snapshot.filter((node) => node.dataset?.levelSpacer === undefined).map(release));
      box.replaceChildren();
      return { retries: 0, unresolved: true };
    }
    const log = [];
    for (let attempt = 0; attempt < 30; attempt++) {
      if (attempt > 0) {
        box.replaceChildren(...snapshot.map((node) => node.cloneNode(true)));
        index = textIndex(box);
      }
      p = applyRules(box, index, p);
      const lineBack = lineStartBefore(index, p);
      const block = blockOf(box, index, p);
      log.push({ p });
      const after = splitAt(box, index, p);
      if (overflows(box, strategy)) {
        // Line boxes can extend below glyph boxes (half-leading); retreat one line.
        log[log.length - 1].overflow = box.scrollHeight - box.clientHeight;
        p = lineBack;
        continue;
      }
      // Repeat until the continuation has at least two lines at the next box's width,
      // or move the whole block when only two lines would remain here.
      const widow = nextBox && after ? widowCheck(box, after, nextBox) : null;
      if (widow && widow.linesAfter < 2) {
        log[log.length - 1].widow = widow;
        if (widow.linesBefore >= 3) { p = lineBack; continue; }
        if (block && block.blockStart > 0 && p > block.blockStart) { p = block.blockStart; continue; }
      }
      if (after) queue.prepend(release(after));
      return { retries: attempt };
    }
    queue.prepend(...snapshot.filter((node) => node.dataset?.levelSpacer === undefined).map(release));
    box.replaceChildren();
    return { retries: 30, failed: true, log, height: box.clientHeight };
  }

  // ---- rectangles of one box ----

  const spans = (element) => element.nodeType === Node.ELEMENT_NODE && getComputedStyle(element).columnSpan === 'all';
  const marginBottom = (element) => parseFloat(getComputedStyle(element).marginBottom) || 0;
  // A head: an element that spans all columns and says something. One without text, such as a spanning rule, is not
  // one, so a band is never measured from it or stretched to.
  const isHead = (element) => spans(element) && /\S/.test(element.textContent);

  function contentTop(box) {
    const style = getComputedStyle(box);
    return box.getBoundingClientRect().top + (parseFloat(style.borderTopWidth) || 0) + (parseFloat(style.paddingTop) || 0);
  }

  // The heads that open a node's content, in order.
  function leadingHeads(parent) {
    const heads = [];
    for (const node of parent.childNodes) {
      if (isBlank(node)) continue;
      if (node.nodeType !== Node.ELEMENT_NODE || !isHead(node)) break;
      heads.push(node);
    }
    return heads;
  }

  // How far below the top of the box its columns start: the bottom of the heads that open it, with their bottom
  // margin. Zero when the box opens with text.
  function openingBand(box) {
    const last = leadingHeads(box).at(-1);
    return last ? last.getBoundingClientRect().bottom + marginBottom(last) - contentTop(box) : 0;
  }

  // What a later rectangle of the box reserves so that its columns start at `band`: an empty spanner, or, when the
  // text that starts it opens with a head of its own, `grow`: that head is made as tall as the band instead, so the
  // two never add up.
  function reserveBand(box, queue, band) {
    box.replaceChildren();
    const first = [...queue.childNodes].find((node) => !isBlank(node));
    if (first?.nodeType === Node.ELEMENT_NODE) {
      const probe = first.cloneNode(true);
      box.append(probe);
      const head = isHead(probe);
      probe.remove();
      if (head) return { grow: band };
    }
    return { spacer: band };
  }

  // Makes the last head of the heads that open the box tall enough for its columns to start at `band`. It works from
  // the laid-out geometry, so collapsed margins and a head that is already tall enough need no special care. The
  // head remembers what it replaced, so `release` can undo this if the flow moves it to another box.
  function growHead(box, band) {
    const last = leadingHeads(box).at(-1);
    if (!last) return;
    const missing = band - (last.getBoundingClientRect().bottom + marginBottom(last) - contentTop(box));
    if (missing < 0.01) return;
    last.dataset.bandGrown = '';
    last.dataset.bandBoxSizing = last.style.boxSizing;
    last.dataset.bandMinHeight = last.style.minHeight;
    last.style.boxSizing = 'border-box';
    last.style.minHeight = `${last.getBoundingClientRect().height + missing}px`;
  }

  // Undoes growHead on a node, or on the heads inside it, that goes back to the queue.
  function release(node) {
    const grown = node.matches?.('[data-band-grown]') ? [node] : [];
    for (const element of [...grown, ...(node.querySelectorAll?.('[data-band-grown]') ?? [])]) {
      element.style.boxSizing = element.dataset.bandBoxSizing;
      element.style.minHeight = element.dataset.bandMinHeight;
      delete element.dataset.bandGrown;
      delete element.dataset.bandBoxSizing;
      delete element.dataset.bandMinHeight;
    }
    return node;
  }

  // `groups[i]` says which box rectangle i belongs to. The first rectangle of a box decides the band; the rectangles
  // after it reserve it.
  function run(html, boxes, strategy, groups) {
    const template = document.createElement('template');
    template.innerHTML = html;
    const queue = template.content;
    // Elements a template composed into the text have no source offsets; number them, so one split across boxes is
    // marked like a Markdown block.
    let composed = 0;
    for (const element of queue.querySelectorAll(':not([data-s]):not(br)')) element.dataset.s = 'c' + composed++;
    const started = performance.now();
    let band = 0;
    const results = boxes.map((box, i) => {
      const continued = groups && i > 0 && groups[i] === groups[i - 1];
      // Nothing to reserve in a rectangle the text never reaches.
      const reserve = continued && band > 0 && hasContent(queue) ? reserveBand(box, queue, band) : undefined;
      const result = flowBox(box, queue, strategy, boxes[i + 1], reserve);
      if (groups && !continued) band = openingBand(box);
      // The room alone left this rectangle no space for text: it stays empty and the text goes on to the next.
      if (reserve && !/\S/.test(box.textContent) && hasContent(queue)) result.bandBlocked = true;
      return result;
    });
    const elapsed = performance.now() - started;
    const overflowText = queue.textContent;
    return { elapsed, results, overflowText };
  }

  // ---- inspection helpers used by the harness ----

  function lines(box) {
    const index = textIndex(box);
    const boxRect = box.getBoundingClientRect();
    const style = getComputedStyle(box);
    const columns = Number(style.columnCount) || 1;
    const gap = parseFloat(style.columnGap) || 0;
    const columnWidth = (box.clientWidth - gap * (columns - 1)) / columns;
    // Character by character, so that words broken across lines (long URLs) are attributed correctly.
    const words = [];
    for (const node of index.nodes) {
      for (let i = 0; i < node.data.length; i++) {
        if (!/\S/.test(node.data[i])) continue;
        range.setStart(node, i);
        range.setEnd(node, i + 1);
        const rect = range.getClientRects()[0];
        if (!rect) continue;
        const column = Math.max(0, Math.floor((rect.left - boxRect.left + 1) / (columnWidth + gap)));
        words.push({ text: node.data[i], column, top: rect.top, left: rect.left });
      }
    }
    words.sort((a, b) => a.column - b.column || a.top - b.top || a.left - b.left);
    const result = [];
    let current = null;
    for (const word of words) {
      if (!current || word.column !== current.column || word.top > current.top + 2) {
        current = { column: word.column, top: word.top, words: [] };
        result.push(current);
      }
      current.words.push(word.text);
    }
    return result.map((line) => line.words.join(''));
  }

  // Checks orphan, widow, and heading rules on the final layout.
  function ruleViolations(box) {
    const violations = [];
    const blocks = [...box.querySelectorAll(BLOCKS)].filter((block) => /\S/.test(block.textContent));
    const last = blocks[blocks.length - 1];
    const first = blocks[0];
    if (last?.classList.contains('split') && last.matches('p') && lineCount(last) < 2) violations.push('orphan');
    if (first?.classList.contains('cont') && first.matches('p') && lineCount(first) < 2) violations.push('widow');
    let lastEnd = [...box.children].filter((child) => /\S/.test(child.textContent)).pop();
    while (lastEnd && !lastEnd.matches(KEEP_NEXT) && !lastEnd.matches('p,li')) {
      const child = [...lastEnd.children].filter((node) => /\S/.test(node.textContent)).pop();
      if (!child) break;
      lastEnd = child;
    }
    if (lastEnd?.matches(KEEP_NEXT)) violations.push('heading at end');
    return violations;
  }

  return { run, lines, ruleViolations };
})();
