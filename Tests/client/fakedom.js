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
    this.ownText = "";
    this.disposed = false;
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
  createElement(tagName) { return new FakeElement(tagName, this); }
}

export function makeDocument() { return new FakeDocument(); }

export function makeElement(tagName = "div") {
  return new FakeDocument().createElement(tagName);
}
