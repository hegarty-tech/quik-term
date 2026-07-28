// A tiny DOM stand-in for the client unit tests. Not a test file itself
// (the `*.test.js` glob skips it), and deliberately not a browser
// emulator: it implements only the handful of APIs the render functions in
// Resources/remote/ actually touch, so those functions can be tested for
// what they *produce* — one button per tab, nested flex containers, a
// terminal element per visible leaf — with no jsdom dependency.

class FakeClassList {
  constructor(el) {
    this.el = el;
    this.tokens = new Set();
  }
  add(...names) { for (const n of names) if (n) this.tokens.add(n); }
  remove(...names) { for (const n of names) this.tokens.delete(n); }
  contains(name) { return this.tokens.has(name); }
  toggle(name, force) {
    const on = force === undefined ? !this.tokens.has(name) : !!force;
    if (on) this.tokens.add(name); else this.tokens.delete(name);
    return on;
  }
  get value() { return [...this.tokens].join(" "); }
  toString() { return this.value; }
}

class FakeElement {
  constructor(tagName, ownerDocument) {
    this.tagName = tagName.toUpperCase();
    this.ownerDocument = ownerDocument;
    this.children = [];
    this.parentNode = null;
    this.dataset = {};
    this.style = {};
    this.classList = new FakeClassList(this);
    this.listeners = new Map();
    this.onclick = null;
    this.onkeydown = null;
    this.ownText = "";
    this.disposed = false;
    this.attributes = new Map();
    this.value = "";
    this.selectionStart = 0;
    this.selectionEnd = 0;
  }

  hasAttribute(name) { return this.attributes.has(name); }
  getAttribute(name) {
    return this.attributes.has(name) ? this.attributes.get(name) : null;
  }
  setAttribute(name, value) { this.attributes.set(name, String(value)); }

  // Focus model, deliberately matching the browser rule that broke the
  // overlays *twice*: a bare <div> reports `tabIndex === -1` yet is NOT
  // focusable — only a declared `tabindex` attribute (or a natively
  // focusable tag) makes it so. Modelling the default as `undefined` here
  // would let a "it's already -1" check pass in tests and still ship an
  // unfocusable, keyboard-dead overlay, which is exactly what happened.
  get tabIndex() {
    return this.attributes.has("tabindex")
      ? Number(this.attributes.get("tabindex")) : -1;
  }
  set tabIndex(value) { this.setAttribute("tabindex", value); }

  get focusable() {
    return this.tagName === "INPUT" || this.tagName === "TEXTAREA"
      || this.attributes.has("tabindex");
  }

  focus() {
    if (!this.focusable) return;
    this.ownerDocument.activeElement = this;
  }

  setSelectionRange(start, end) {
    this.selectionStart = start;
    this.selectionEnd = end;
  }

  get className() { return this.classList.value; }
  set className(value) {
    this.classList.tokens = new Set(String(value).split(/\s+/).filter(Boolean));
  }

  get textContent() {
    if (this.children.length === 0) return this.ownText;
    return this.ownText + this.children.map((c) => c.textContent).join("");
  }
  set textContent(value) {
    this.children = [];
    this.ownText = value == null ? "" : String(value);
  }

  appendChild(child) {
    child.parentNode = this;
    this.children.push(child);
    return child;
  }
  replaceChildren(...kids) {
    for (const c of this.children) c.parentNode = null;
    this.children = [];
    this.ownText = "";
    for (const k of kids) this.appendChild(k);
  }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.children.indexOf(this);
    if (i >= 0) this.parentNode.children.splice(i, 1);
    this.parentNode = null;
  }

  addEventListener(type, fn) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(fn);
  }

  /** Fires `type` on this element; `onclick`-style props fire too. */
  dispatch(type, event = {}) {
    const ev = { type, target: this, stopPropagation() { ev.stopped = true; },
                 preventDefault() { ev.defaulted = false; }, ...event };
    const prop = this["on" + type];
    if (typeof prop === "function") prop(ev);
    for (const fn of this.listeners.get(type) || []) fn(ev);
    return ev;
  }
  click(event) { return this.dispatch("click", event); }

  /** Depth-first descendants (excluding self). */
  descendants() {
    return this.children.flatMap((c) => [c, ...c.descendants()]);
  }
  /** Supports only `.class` and `tag` selectors — all the tests need. */
  querySelectorAll(selector) {
    const match = selector.startsWith(".")
      ? (el) => el.classList.contains(selector.slice(1))
      : (el) => el.tagName === selector.toUpperCase();
    return this.descendants().filter(match);
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
}

class FakeDocument {
  constructor() {
    /** Stands in for the terminal's helper textarea: what has focus when
     *  nothing has claimed it, and where leaked keystrokes end up. */
    this.activeElement = null;
  }
  createElement(tagName) { return new FakeElement(tagName, this); }

  /**
   * Fires a keydown the way a browser does: at whatever element currently
   * holds focus, then bubbling up through its ancestors. An overlay that
   * never took focus therefore sees nothing — which is exactly the defect
   * being guarded against, so dispatching straight at the overlay root (as
   * the older tests do) would prove nothing about it.
   */
  keydown(event = {}) {
    let node = this.activeElement;
    const ev = { type: "keydown", target: node,
                 stopPropagation() { ev.stopped = true; },
                 preventDefault() { ev.defaulted = false; }, ...event };
    while (node) {
      if (typeof node.onkeydown === "function") node.onkeydown(ev);
      for (const fn of node.listeners.get("keydown") || []) fn(ev);
      node = node.parentNode;
    }
    return ev;
  }
}

export function makeDocument() { return new FakeDocument(); }

export function makeElement(tagName = "div") {
  return new FakeDocument().createElement(tagName);
}
