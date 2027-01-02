// Shared DOM, icon, symbol, and notification helpers for the interactive demonstration page.

import { KINDS, TINT_COLORS } from "../demonstrationStore.js";
import { tablerIconPaths } from "../tablerIconPaths.js";
import { demoMessage } from "./i18n.js";

const SVG_NAMESPACE = "http://www.w3.org/2000/svg";
const NOTICE_MILLISECONDS = 2600;

/**
 * A new element named `tag`, with each attribute that is not null, undefined or false
 * (one that is true is given an empty value), and the children that are not null or undefined.
 */
export function element(doc, tag, attributes = {}, ...children) {
  const created = doc.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (value === null || value === undefined || value === false) continue;
    created.setAttribute(name, value === true ? "" : String(value));
  }
  created.append(...children.filter((child) => child !== null && child !== undefined));
  return created;
}

export function iconElement(doc, name, color = "currentColor") {
  const svg = doc.createElementNS(SVG_NAMESPACE, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  svg.setAttribute("class", "icon");
  const path = doc.createElementNS(SVG_NAMESPACE, "path");
  path.setAttribute("d", tablerIconPaths[name] ?? "");
  path.setAttribute("fill", color);
  svg.append(path);
  return svg;
}

/** A reaction's emoji or its tinted icon, as the chosen style has it. */
export function symbolElement(doc, reaction, style) {
  const symbol = element(doc, "span", { class: "symbol", "data-symbol-style": style });
  if (style === "emoji" && reaction.emoji) symbol.textContent = reaction.emoji;
  else symbol.append(iconElement(doc, reaction.icon.name, TINT_COLORS[reaction.icon.tint]));
  return symbol;
}

export function countText(count, docOrLang = "en") {
  return count === 1
    ? demoMessage(docOrLang, "count.one")
    : demoMessage(docOrLang, "count.many", { count });
}

export function kindIcon(kind) {
  return KINDS.find((candidate) => candidate.id === kind)?.icon ?? "file";
}

export function elementOf(target) {
  return target?.nodeType === 1 ? target : target?.parentElement ?? null;
}

export function revokePicture(item) {
  if (item?.picture?.startsWith("blob:")) URL.revokeObjectURL(item.picture);
}

export function createNotice(doc) {
  const noticeElement = doc.getElementById("notice");
  let noticeTimer = null;

  return {
    show(text) {
      noticeElement.textContent = text;
      noticeElement.classList.add("is-shown");
      clearTimeout(noticeTimer);
      noticeTimer = setTimeout(() => noticeElement.classList.remove("is-shown"), NOTICE_MILLISECONDS);
    },
  };
}
