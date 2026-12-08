import test from "node:test";
import assert from "node:assert/strict";
import { runInNewContext } from "node:vm";
import { readFileSync, statSync } from "node:fs";
const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const css = readFileSync(new URL("../site-experience.css", import.meta.url), "utf8");
const source = readFileSync(new URL("../modules/site-experience.js", import.meta.url), "utf8");

test("Sitewide UX loads without replacing the app, Dashboard, or its original CSS", () => {
  assert.match(html, /site-experience\.css\?v=20261123\.2/);
  assert.match(html, /modules\/site-experience\.js\?v=20261208\.1/);
  assert.match(html, /dashboard-motion\.css\?v=20261123\.1/);
  assert.match(html, /app\.min\.js\?v=5\.12\.9\.819/);
  assert.doesNotMatch(css, /(?:^|\n)\s*(?:body|:root)\s*\{/);
});

test("Welcome uses the existing school crest instead of BNK letters", () => {
  assert.ok(source.includes('document.createElement("img")'));
  assert.ok(source.includes('schoolLogo.className = "bnk-welcome-school-logo"'));
  assert.ok(source.includes('schoolLogo.src = "./school-logo.png?v=20261029"'));
  assert.ok(source.includes('schoolLogo.alt = "ตราสัญลักษณ์โรงเรียนบ้านหนองเขียว"'));
  assert.ok(!source.includes('letters.textContent = "BNK"'));
  assert.ok(source.includes('brand.textContent = "BNK SCHOOL OS"'));
  assert.ok(source.includes('bnk:ux:welcome:v2'));
  assert.ok(source.includes('skip.textContent = "ข้าม"'));
  assert.ok(source.includes('prefers-reduced-motion: reduce'));
  assert.ok(css.includes(".bnk-welcome-overlay"));
  assert.ok(css.includes(".bnk-welcome-orbit"));
  assert.ok(css.includes(".bnk-welcome-school-logo"));
  assert.ok(statSync(new URL("../school-logo.png", import.meta.url)).size > 10000);
});

test("Navigation buttons use the existing permission-scoped view controls", () => {
  assert.match(source, /app\.querySelectorAll\("\[data-view\]"\)/);
  assert.match(source, /if \(!button\) return false; \/\/ Never bypass visibility\/role permissions/);
  assert.match(source, /button\.click\(\)/);
  assert.match(source, /history\.pushState/);
  assert.match(source, /history\.replaceState/);
  assert.match(source, /window\.addEventListener\("popstate"/);
  assert.match(source, /function goBack\(\)/);
  assert.match(source, /sessionStorage\.getItem/);
});

test("Navigation, loading and buttons retain accessible fallback and user input safety", () => {
  assert.match(source, /function dirtyModalPresent\(\)/);
  assert.match(source, /event\.stopImmediatePropagation\(\)/);
  assert.match(source, /aria-label", "เส้นทางนำทาง"/);
  assert.match(css, /\.bnk-module-loading \.bnk-loading-spinner/);
  assert.match(css, /prefers-reduced-motion: reduce/);
  assert.doesNotMatch(source, /supabase\.|fetch\(|localStorage/);
});


// Execute the actual site's registered listeners with a small history/DOM harness.
// A native fragment navigation can deliver popstate with no application history marker.
function registrationNavigationHarness() {
  const marker = "bnkSchoolUxView", academic = "module:academic_registration";
  let rendered = academic;
  const calls = [], handlers = {}, documentHandlers = {}, store = new Map();
  const location = { hash: "", pathname: "/", search: "?test=1" };
  const history = {
    state: { [marker]: academic, bnkUxDepth: 1 },
    replaceState(next, _, url) { this.state = next; if (url) location.hash = ""; calls.push(["replace", next, url]); },
    pushState(next, _, url) { this.state = next; if (url) location.hash = ""; calls.push(["push", next, url]); },
    back() { calls.push(["back"]); }
  };
  const buttons = ["dashboard", academic, "module:leave_management"].map(view => ({
    dataset: { view }, disabled: false, textContent: view,
    closest: () => null, querySelector: () => null,
    click() { rendered = view; calls.push(["activate", view]); }
  }));
  const toolbar = { remove() {} };
  const content = { querySelector: selector => selector === "[data-bnk-ux-toolbar]" ? toolbar : null };
  const app = {
    contains: () => true,
    querySelectorAll: () => buttons,
    querySelector(selector) {
      if (selector === ".dashboard") return {};
      if (selector === ".dashboard .content") return content;
      if (selector === ".sidebar [data-view].active") return buttons.find(b => b.dataset.view === rendered);
      if (selector === ".academic-registration-shell") return rendered === academic ? {} : null;
      if (selector === ".home-dashboard-v2") return rendered === "dashboard" ? {} : null;
      return null;
    }
  };
  const document = {
    getElementById: id => id === "app" ? app : null,
    addEventListener: (name, fn) => { documentHandlers[name] = fn; }
  };
  const window = {
    location, matchMedia: () => ({ matches: true }),
    addEventListener: (name, fn) => { handlers[name] = fn; }
  };
  runInNewContext(source, {
    document, window, history,
    sessionStorage: { getItem: k => store.get(k) ?? null, setItem: (k,v) => store.set(k,v), removeItem: k => store.delete(k) },
    MutationObserver: class { observe() {} },
    requestAnimationFrame: fn => fn()
  });
  calls.length = 0;
  return {
    marker, academic, calls, history, location, store,
    pop(hash, entryState) { location.hash = hash; history.state = entryState; handlers.popstate({ state: entryState }); },
    hashOnly(hash) { location.hash = hash; history.state = null; handlers.hashchange(); },
    navigate(view) {
      const target = buttons.find(b => b.dataset.view === view);
      documentHandlers.click({ target: { closest: selector => selector === "[data-view]" ? target : null } });
      target.click();
    }
  };
}

test("opening and closing transfer and certificate details never activates Dashboard", () => {
  const h = registrationNavigationHarness();
  const original = h.history.state;
  for (const type of ["transfer", "certificate"]) {
    h.pop("#academic-" + type + "-detail-test-id", null);
    assert.equal(h.history.state[h.marker], h.academic);
    const detail = h.history.state;
    h.pop("#academic-" + type + "-list", null);
    assert.equal(h.history.state[h.marker], h.academic);
    h.pop("#academic-" + type + "-detail-test-id", detail);
    h.pop("", original);
  }
  assert.equal(h.calls.some(c => c[0] === "activate"), false);
  assert.equal(h.store.get("bnk:ux:route:v1"), h.academic);
});

test("hashchange-only navigation keeps the registration route and toolbar history", () => {
  const h = registrationNavigationHarness();
  h.hashOnly("#academic-transfer-detail-test-id");
  assert.equal(h.history.state[h.marker], h.academic);
  assert.equal(h.history.state.bnkUxDepth, 2);
  assert.equal(h.calls.some(c => c[0] === "activate"), false);
});

test("explicit module navigation clears stale academic fragment and browser Back still navigates normally", () => {
  const h = registrationNavigationHarness();
  h.pop("#academic-transfer-detail-test-id", null);
  h.navigate("module:leave_management");
  assert.equal(h.location.hash, "");
  assert.equal(h.history.state[h.marker], "module:leave_management");
  assert.equal(h.calls.find(c => c[0] === "push")[2], "/?test=1");
  h.pop("", { [h.marker]: "dashboard", bnkUxDepth: 0 });
  assert.ok(h.calls.some(c => c[0] === "activate" && c[1] === "dashboard"));
});

test("non-academic fragments do not bypass the existing global router", () => {
  const h = registrationNavigationHarness();
  h.pop("#unrelated-fragment", null);
  assert.ok(h.calls.some(c => c[0] === "activate" && c[1] === "dashboard"));
});
