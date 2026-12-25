// Canonical keyboard-shortcut hydration using Tabler modifier icons and CSS keycaps.
// Progressive enhancement: raw HTML carries readable fallback text inside `<kbd data-keys="...">`,
// hydrated into individual tactile keycaps with OS-aware chord swapping and accessible labels.

import { element, iconElement } from "./elements.js";

const KEY_SPECS = {
  cmd: { label: "Command", render: (doc) => iconElement(doc, "command") },
  opt: { label: "Option", render: (doc) => iconElement(doc, "option") },
  ctrl: { label: "Control", render: (doc) => iconElement(doc, "chevron-up") },
  shift: { label: "Shift", render: (doc) => iconElement(doc, "arrow-big-up") },
  delete: { label: "Delete", render: (doc) => iconElement(doc, "backspace") },
  alt: { label: "Alt", text: "Alt", wide: true },
  "pc-ctrl": { label: "Ctrl", text: "Ctrl", wide: true },
  space: { label: "Space", text: "Space", wide: true },
  esc: { label: "Escape", text: "Esc", wide: true },
};

export function isApplePlatform(win = window) {
  const platformHint = win?.navigator?.platform || win?.navigator?.userAgent || "";
  return /Mac|iPhone|iPad|iPod/i.test(platformHint);
}

function parseTokens(keys) {
  return String(keys ?? "")
    .split("+")
    .map((part) => part.trim())
    .filter(Boolean);
}

function keyLabel(token) {
  const spec = KEY_SPECS[token.toLowerCase()];
  if (spec) return spec.label;
  if (/^[a-z]$/i.test(token)) return token.toUpperCase();
  return token;
}

export function formatShortcutLabel(keys) {
  return parseTokens(keys).map(keyLabel).join("-");
}

export function createKeyElement(doc, token, { ariaHidden = true } = {}) {
  const lower = token.toLowerCase();
  const spec = KEY_SPECS[lower];
  const className = spec?.wide ? "key is-wide" : "key";
  const attrs = ariaHidden ? { class: className, "aria-hidden": "true" } : { class: className };
  if (spec?.render) return element(doc, "kbd", attrs, spec.render(doc));
  const text = spec?.text ?? (/^[a-z]$/i.test(token) ? token.toUpperCase() : token);
  return element(doc, "kbd", attrs, text);
}

export function hydrateShortcuts(doc = document, win = window) {
  const apple = isApplePlatform(win);
  for (const host of doc.querySelectorAll("kbd[data-keys]")) {
    const activeKeys = !apple && host.dataset.keysOther ? host.dataset.keysOther : host.dataset.keys;
    const tokens = parseTokens(activeKeys);
    if (tokens.length === 0) continue;

    const spoken = !apple && host.dataset.labelOther
      ? host.dataset.labelOther
      : (apple && host.dataset.label ? host.dataset.label : formatShortcutLabel(activeKeys));

    host.classList.add("shortcut");
    host.setAttribute("title", spoken);
    host.dataset.activeKeys = activeKeys;
    host.dataset.hydrated = "true";

    host.replaceChildren(
      element(doc, "span", { class: "visually-hidden" }, spoken),
      ...tokens.map((token) => createKeyElement(doc, token)),
    );
  }
}
