// The page reader. The extension runs `read` in the page's top frame when Hawkeye asks (it is
// serialized, so everything it uses is defined inside it). It answers with positions in the top
// frame's viewport, in CSS pixels; Hawkeye turns them into screen points.
//
// What it sends: positions, element kinds and short labels (an aria-label, a button's text, an
// image's alt text, a field's placeholder). Never what is typed into a field.
//
// Requests:
//   snapshot            every visible clickable element and scrolling box
//   find {query}        visible text and labels containing the query, with what clicking hits
//   frames {ids}        where earlier elements are now (after a scroll), null if gone
//   scroll {target, dx, dy}  scroll a box (or the page) by that much

export function read(op, args = {}) {
  const started = performance.now();
  const BUDGET = 150; // ms; past it the answer is marked partial
  const state = (globalThis.__hawkeye ??= { ids: new WeakMap(), refs: new Map(), next: 1 });
  const view = { w: innerWidth, h: innerHeight };

  // ---- identities that last as long as the element does ----
  function idOf(el) {
    let id = state.ids.get(el);
    if (!id) {
      id = state.next++;
      state.ids.set(el, id);
    }
    state.refs.set(id, new WeakRef(el));
    return id;
  }
  function lookup(id) {
    const el = state.refs.get(id)?.deref();
    return el && el.isConnected ? el : null;
  }
  // Numeric element IDs start over on navigation and in each tab. Only an
  // enabled button in the original document can be used for another click.
  function buttonDocument(el, role) {
    if (role !== "AXButton" || el.matches(':disabled, [aria-disabled="true" i]')) return;
    return state.documentID ??= crypto.getRandomValues(new Uint32Array(4)).join("-");
  }

  // ---- geometry ----
  const rect = (x, y, w, h) => ({ x, y, w, h });
  function intersect(a, b) {
    const x = Math.max(a.x, b.x), y = Math.max(a.y, b.y);
    const r = Math.min(a.x + a.w, b.x + b.w), bottom = Math.min(a.y + a.h, b.y + b.h);
    return r > x && bottom > y ? rect(x, y, r - x, bottom - y) : null;
  }
  const round = (r) => r && rect(Math.round(r.x * 10) / 10, Math.round(r.y * 10) / 10,
                                 Math.round(r.w * 10) / 10, Math.round(r.h * 10) / 10);

  // Each document to read: the top one, and same-origin frames inside it, with the offset of their
  // viewport in the top frame's and the part of it that shows. Frames from other sites can't be
  // read: they are reported as holes, for Hawkeye to cover with what Accessibility finds there.
  const docs = [];
  const holes = [];
  function addDoc(doc, ox, oy, clip, depth) {
    docs.push({ doc, ox, oy, clip });
    if (depth >= 3) return;
    for (const frame of doc.querySelectorAll("iframe, frame")) {
      const r = frame.getBoundingClientRect();
      const box = rect(r.x + ox + frame.clientLeft, r.y + oy + frame.clientTop, frame.clientWidth, frame.clientHeight);
      const shown = intersect(box, clip);
      if (!shown || shown.w < 8 || shown.h < 8) continue;
      let inner = null;
      try { inner = frame.contentDocument; } catch { inner = null; }
      if (inner?.documentElement) addDoc(inner, box.x, box.y, shown, depth + 1);
      else holes.push(round(shown));
    }
  }
  addDoc(document, 0, 0, rect(0, 0, view.w, view.h), 0);

  function place(el, d) {
    const r = el.getBoundingClientRect();
    return rect(r.x + d.ox, r.y + d.oy, r.width, r.height);
  }

  // ---- visibility ----
  function containsComposed(outer, node) {
    for (let n = node; n; n = n.parentNode || n.host) if (n === outer) return true;
    return false;
  }
  function hitAt(d, x, y) {
    let hit = d.doc.elementFromPoint(x - d.ox, y - d.oy);
    while (hit?.shadowRoot) {
      const inner = hit.shadowRoot.elementFromPoint(x - d.ox, y - d.oy);
      if (!inner || inner === hit) break;
      hit = inner;
    }
    return hit;
  }
  function styled(el) {
    return el.checkVisibility?.({ opacityProperty: true, visibilityProperty: true,
                                  checkOpacity: true, checkVisibilityCSS: true }) ?? true;
  }
  // Where it can be seen, as a fraction of `shown`: its center, or failing that a point near a
  // corner (a sticky header or a dialog over the middle). Null when nothing of it shows. Hawkeye
  // clicks there, not at the center, so a partly covered element is never clicked through its cover.
  function seen(el, shown, d, alsoAncestors = false) {
    const points = [[0.5, 0.5], [0.2, 0.25], [0.8, 0.25], [0.2, 0.75], [0.8, 0.75]];
    for (const [fx, fy] of points) {
      const hit = hitAt(d, shown.x + shown.w * fx, shown.y + shown.h * fy);
      if (!hit) continue;
      if (hit === el || containsComposed(el, hit)) return [fx, fy];
      if (alsoAncestors && containsComposed(hit, el) && hit !== d.doc.body && hit !== d.doc.documentElement) return [fx, fy];
      if (el.labels && [...el.labels].some((l) => containsComposed(l, hit))) return [fx, fy];
    }
    return null;
  }

  // ---- what an element is ----
  const ROLES = {
    button: "AXButton", link: "AXLink", tab: "AXRadioButton", menuitem: "AXMenuItem",
    menuitemcheckbox: "AXMenuItem", menuitemradio: "AXMenuItem", checkbox: "AXCheckBox",
    radio: "AXRadioButton", switch: "AXCheckBox", option: "AXRow", treeitem: "AXRow",
    combobox: "AXComboBox", textbox: "AXTextField", searchbox: "AXSearchField", gridcell: "AXCell",
  };
  const TEXT_INPUTS = new Set(["text", "search", "email", "url", "tel", "password", "number", "date",
                               "datetime-local", "month", "time", "week", ""]);
  // A kind of element (an AX role, so Hawkeye treats it like the same control elsewhere), and
  // whether it says outright that it is clickable ("strong") or only looks it ("weak").
  function kind(el) {
    const tag = el.localName;
    const role = (el.getAttribute("role") || "").split(" ")[0];
    if (ROLES[role]) return { role: ROLES[role], strong: true };
    if (tag === "a" && el.hasAttribute("href")) return { role: "AXLink", strong: true };
    if (tag === "button" || tag === "summary") return { role: "AXButton", strong: true };
    if (tag === "select") return { role: "AXPopUpButton", strong: true };
    if (tag === "textarea") return { role: "AXTextArea", strong: true };
    if (tag === "input") {
      const type = (el.getAttribute("type") || "").toLowerCase();
      if (type === "hidden") return null;
      if (type === "checkbox") return { role: "AXCheckBox", strong: true };
      if (type === "radio") return { role: "AXRadioButton", strong: true };
      if (type === "search") return { role: "AXSearchField", strong: true };
      if (TEXT_INPUTS.has(type)) return { role: "AXTextField", strong: true };
      return { role: "AXButton", strong: true };
    }
    if (el.isContentEditable && !el.parentElement?.isContentEditable) return { role: "AXTextArea", strong: true };
    if (tag === "label" && el.control && !styled(el.control)) return { role: "AXCheckBox", strong: true };
    if (el.hasAttribute("onclick")) return { role: "AXButton", strong: false };
    if (el.hasAttribute("tabindex") && el.tabIndex >= 0 && tag !== "body" && tag !== "html") return { role: "AXButton", strong: false };
    return null;
  }

  const clean = (s) => (s || "").replace(/\s+/g, " ").trim().slice(0, 100);
  // Somewhere text is typed: a field, an editable box (a mail draft, a chat message), a textbox role.
  const FIELD_ROLES = new Set(["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]);
  const typedInto = (el) => el.isContentEditable || FIELD_ROLES.has(kind(el)?.role)
                            || ["textbox", "searchbox", "combobox"].includes(el.getAttribute?.("role"));
  function label(el) {
    const aria = el.getAttribute("aria-label");
    if (aria?.trim()) return clean(aria);
    const by = el.getAttribute("aria-labelledby");
    if (by) {
      const text = by.split(/\s+/).map((id) => el.ownerDocument.getElementById(id)?.innerText || "").join(" ");
      if (text.trim()) return clean(text);
    }
    const tag = el.localName;
    const type = (el.getAttribute("type") || "").toLowerCase();
    if (tag === "input" && ["button", "submit", "reset"].includes(type)) return clean(el.value);
    if (tag === "select" || typedInto(el)) {
      // A field's label or placeholder: never what is in it.
      return clean(el.labels?.[0]?.innerText || el.getAttribute("placeholder") || el.getAttribute("aria-placeholder")
                   || el.getAttribute("title") || el.getAttribute("name"));
    }
    // A wrapper around a field or an editable box would read out what is typed there.
    const holdsTyping = el.querySelector?.('textarea, [contenteditable=""], [contenteditable="true"], [role="textbox"]');
    const text = holdsTyping ? "" : clean(el.innerText);
    if (text) return text;
    return clean(el.getAttribute("title") || el.querySelector?.("img[alt]")?.getAttribute("alt")
                 || el.querySelector?.("svg title")?.textContent);
  }

  // ---- one pass over every element, shadow roots included ----
  const SKIP = new Set(["script", "style", "noscript", "template", "head", "meta", "link", "svg"]);
  let partial = false;
  function walk(visit) {
    let count = 0;
    for (const d of docs) {
      const stack = d.doc.body ? [d.doc.body] : [];
      while (stack.length) {
        const el = stack.pop();
        if (++count % 200 === 0 && performance.now() - started > BUDGET) { partial = true; return; }
        if (SKIP.has(el.localName)) {
          if (el.localName === "svg") visit(el, d); // an icon can be the button
          continue;
        }
        if (visit(el, d) === false) continue; // nothing inside it is read
        const kids = el.children;
        for (let i = kids.length - 1; i >= 0; i--) stack.push(kids[i]);
        if (el.shadowRoot) {
          const inner = el.shadowRoot.children;
          for (let i = inner.length - 1; i >= 0; i--) stack.push(inner[i]);
        }
      }
    }
  }
  const parentOf = (el) => el.parentElement || el.parentNode?.host || null;

  // ---- scrolling boxes ----
  function scrollsBy(el, style) {
    const y = /(auto|scroll|overlay)/.test(style.overflowY) && el.scrollHeight > el.clientHeight + 2;
    const x = /(auto|scroll|overlay)/.test(style.overflowX) && el.scrollWidth > el.clientWidth + 2;
    return { x, y };
  }
  function pageScrolls(d) {
    const root = d.doc.scrollingElement || d.doc.documentElement;
    const html = getComputedStyle(d.doc.documentElement), body = d.doc.body && getComputedStyle(d.doc.body);
    const blocked = (axis) => html[axis] === "hidden" || html[axis] === "clip" || (body && (body[axis] === "hidden" || body[axis] === "clip"));
    return { root, y: root.scrollHeight > root.clientHeight + 2 && !blocked("overflowY"),
             x: root.scrollWidth > root.clientWidth + 2 && !blocked("overflowX") };
  }
  // A point where the wheel reaches this box rather than one inside it, for the trackpad.
  function aimFor(el, shown, d, boxes) {
    for (const [fx, fy] of [[0.5, 0.5], [0.5, 0.25], [0.5, 0.75], [0.25, 0.5], [0.75, 0.5]]) {
      const x = shown.x + shown.w * fx, y = shown.y + shown.h * fy;
      let hit = hitAt(d, x, y);
      while (hit && !boxes.has(hit) && hit !== el) hit = parentOf(hit);
      if (hit === el || (!hit && el === d.doc.scrollingElement)) return { x: Math.round(x), y: Math.round(y) };
    }
    return null;
  }

  function snapshot() {
    const items = [], areas = [], boxes = new Set();
    const candidates = [];
    const cursor = new Map();
    walk((el, d) => {
      const r = place(el, d);
      if (r.w < 4 || r.h < 4) return;
      const shown = intersect(r, d.clip);
      if (!shown) return;
      const style = getComputedStyle(el);
      cursor.set(el, style.cursor);
      const scrolls = scrollsBy(el, style);
      if ((scrolls.x || scrolls.y) && shown.w >= 120 && shown.h >= 80) {
        boxes.add(el);
        areas.push({ el, d, shown, scrolls });
      }
      const k = kind(el);
      const pointer = !k && style.cursor === "pointer" && cursor.get(parentOf(el)) !== "pointer";
      if (k || pointer) candidates.push({ el, d, r, shown, k: k || { role: "AXButton", strong: false } });
    });
    for (const d of docs) {
      const page = pageScrolls(d);
      if ((page.x || page.y) && d.clip.w >= 120 && d.clip.h >= 80) {
        boxes.add(page.root);
        areas.push({ el: page.root, d, shown: d.clip, scrolls: page, page: true });
      }
    }

    // Keep the outermost of nested clickables, unless the inner one is a separate, smaller target
    // (a button on a card). Things that only look clickable give way to anything around them.
    const area = view.w * view.h;
    const chosen = new Set(candidates.map((c) => c.el));
    const byEl = new Map(candidates.map((c) => [c.el, c]));
    for (const c of candidates) {
      if (!chosen.has(c.el)) continue;
      const size = c.shown.w * c.shown.h;
      if (size > (c.k.strong ? 0.8 : 0.2) * area) { chosen.delete(c.el); continue; }
      for (let p = parentOf(c.el), depth = 0; p && depth < 40; p = parentOf(p), depth++) {
        const outer = byEl.get(p);
        if (!outer || !chosen.has(p)) continue;
        if (!c.k.strong || c.shown.w * c.shown.h >= 0.7 * outer.shown.w * outer.shown.h) chosen.delete(c.el);
        break;
      }
    }
    const scrollerOf = (el) => {
      for (let p = parentOf(el); p; p = parentOf(p)) if (boxes.has(p)) return p;
      return null;
    };
    for (const c of candidates) {
      if (!chosen.has(c.el) || !styled(c.el)) continue;
      const at = seen(c.el, c.shown, c.d);
      if (!at) continue;
      const box = scrollerOf(c.el) || (pageScrolls(c.d).y ? (c.d.doc.scrollingElement || c.d.doc.documentElement) : null);
      items.push({ id: idOf(c.el), role: c.k.role, label: label(c.el), frame: round(c.r), shown: round(c.shown),
                   buttonDocument: buttonDocument(c.el, c.k.role),
                   at: at[0] === 0.5 && at[1] === 0.5 ? undefined : at,
                   weak: !c.k.strong || undefined, scroller: box ? idOf(box) : undefined });
    }
    const listed = [];
    for (const a of areas) {
      if (!a.page && (!styled(a.el) || !seen(a.el, a.shown, a.d))) continue;
      const el = a.el;
      listed.push({ id: idOf(el), label: clean(el.getAttribute?.("aria-label")) || (a.page ? "Page" : ""),
                          frame: round(a.shown), aim: aimFor(el, a.shown, a.d, boxes), page: a.page || undefined,
                          x: a.scrolls.x || undefined, y: a.scrolls.y || undefined,
                          left: Math.round(el.scrollLeft), top: Math.round(el.scrollTop),
                          max: Math.round(el.scrollHeight - el.clientHeight) });
    }
    return { items, areas: listed };
  }

  // ---- search ----
  function find(query) {
    const words = clean(query);
    if (!words) return { matches: [] };
    const pattern = new RegExp(words.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/ /g, "\\s+"), "gi");
    const matches = [];
    const clickableAround = (el) => {
      for (let p = el, depth = 0; p && depth < 15; p = parentOf(p), depth++) {
        if (p.nodeType !== 1) continue;
        const k = kind(p);
        if (k?.strong) return { el: p, k };
        if (getComputedStyle(p).cursor === "pointer" && getComputedStyle(parentOf(p) || p).cursor !== "pointer") {
          return { el: p, k: k || { role: "AXButton", strong: false } };
        }
      }
      return null;
    };
    // `seenAt`: where the matching text (or labelled element) shows, as a fraction of `shownHit`.
    // The click goes there, given as a fraction of the target's own visible frame.
    const add = (el, d, shownHit, seenAt, text, tier) => {
      const around = clickableAround(el);
      const target = around?.el;
      const box = target ? place(target, d) : shownHit;
      const shown = intersect(box, d.clip);
      if (!shown) return;
      const px = shownHit.x + shownHit.w * seenAt[0], py = shownHit.y + shownHit.h * seenAt[1];
      const at = [Math.round((px - shown.x) / shown.w * 1000) / 1000, Math.round((py - shown.y) / shown.h * 1000) / 1000];
      matches.push({ id: target ? idOf(target) : undefined, role: around ? around.k.role : "AXStaticText",
                     buttonDocument: target ? buttonDocument(target, around.k.role) : undefined,
                     label: (target && label(target)) || clean(text), text: clean(text), tier,
                     frame: round(shown), at });
    };
    walk((el, d) => {
      if (matches.length >= 300) return;
      // Labels that aren't drawn: an icon's aria-label, a tooltip, alt text. A placeholder is drawn.
      for (const [name, tier] of [["aria-label", "icon"], ["title", "icon"], ["alt", "icon"], ["placeholder", "text"]]) {
        const value = el.getAttribute(name);
        if (!value || !(pattern.lastIndex = 0, pattern.test(value))) continue;
        const r = place(el, d), shown = intersect(r, d.clip);
        const at = shown && r.w >= 4 && r.h >= 4 && styled(el) ? seen(el, shown, d, true) : null;
        if (at) add(el, d, shown, at, value, tier);
        break;
      }
      // What is typed stays private: nothing inside a field or an editable box is read.
      if (el.localName === "textarea" || el.localName === "input" || typedInto(el)) return false;
      if (el.localName === "svg") return;
      for (const node of el.childNodes) {
        if (node.nodeType !== 3 || !node.data.trim()) continue;
        pattern.lastIndex = 0;
        let m;
        while ((m = pattern.exec(node.data)) && matches.length < 300) {
          const range = d.doc.createRange();
          range.setStart(node, m.index);
          range.setEnd(node, m.index + m[0].length);
          const box = [...range.getClientRects()].find((r) => r.width > 0 && r.height > 0);
          if (!box) continue;
          const r = rect(box.x + d.ox, box.y + d.oy, box.width, box.height);
          const shown = intersect(r, d.clip);
          const at = shown && styled(el) ? seen(el, shown, d, true) : null;
          if (at) add(el, d, shown, at, node.data, "text");
        }
      }
    });
    return { matches };
  }

  // ---- answers ----
  const base = { url: location.href, title: document.title, viewport: view, holes };
  let body;
  if (op === "snapshot") body = snapshot();
  else if (op === "find") body = find(args.query || "");
  else if (op === "frames") {
    const frames = {};
    for (const id of args.ids || []) {
      const el = lookup(id);
      if (!el) { frames[id] = null; continue; }
      const d = docs.find((d) => d.doc === el.ownerDocument);
      frames[id] = d ? round(place(el, d)) : null;
    }
    body = { frames };
  } else if (op === "scroll") {
    const el = lookup(args.target);
    if (!el) return { ...base, error: "gone" };
    el.scrollBy({ left: args.dx || 0, top: args.dy || 0, behavior: "instant" });
    body = { top: Math.round(el.scrollTop), max: Math.round(el.scrollHeight - el.clientHeight) };
  } else {
    return { error: `unknown request ${op}` };
  }
  return { ...base, ...body, partial: partial || undefined, ms: Math.round(performance.now() - started) };
}
