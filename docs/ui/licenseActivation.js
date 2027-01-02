// Client-side-only license activation banner rendered from the URL fragment (`#license=ULB2...` or legacy `#license=ULB1...`).
// The fragment after `#` is never sent over HTTP; clicking the button opens the macOS app locally.

import { demoMessage } from "./i18n.js";

const LICENSE_KEY_PATTERN = /^ULB[12]\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
const MAXIMUM_ULB1_KEY_LENGTH = 2048;
const MAXIMUM_ULB2_P384_KEY_LENGTH = 2048;
const MAXIMUM_ULB2_MLDSA65_KEY_LENGTH = 8192;

function decodePayloadPreview(rawKey) {
  try {
    const payloadSegment = rawKey.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const padded = payloadSegment + "=".repeat((4 - (payloadSegment.length % 4)) % 4);
    const parsed = JSON.parse(atob(padded));
    return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function hasLicenseFragment(hash) {
  if (typeof hash !== "string" || !hash.startsWith("#")) return false;
  for (const part of hash.slice(1).split("&")) {
    const equals = part.indexOf("=");
    if (equals > 0 && part.slice(0, equals) === "license") {
      return true;
    }
  }
  return false;
}

export function parseLicenseFragment(hash) {
  if (typeof hash !== "string" || !hash.startsWith("#")) return null;
  const body = hash.slice(1);
  for (const part of body.split("&")) {
    const equals = part.indexOf("=");
    if (equals <= 0) continue;
    const name = part.slice(0, equals);
    if (name !== "license") continue;
    let rawValue;
    try {
      rawValue = decodeURIComponent(part.slice(equals + 1)).trim();
    } catch {
      return null;
    }
    if (rawValue.length === 0 || !LICENSE_KEY_PATTERN.test(rawValue)) {
      return null;
    }
    const isV1 = rawValue.startsWith("ULB1.");
    const parsed = decodePayloadPreview(rawValue);
    let maxLength;
    if (isV1) {
      maxLength = MAXIMUM_ULB1_KEY_LENGTH;
    } else if (parsed?.alg === "ecdsa-p384-sha384") {
      maxLength = MAXIMUM_ULB2_P384_KEY_LENGTH;
    } else if (parsed?.alg === "ml-dsa-65") {
      maxLength = MAXIMUM_ULB2_MLDSA65_KEY_LENGTH;
    } else {
      return null;
    }
    if (rawValue.length > maxLength) {
      return null;
    }
    let edition = null;
    if (typeof parsed?.edition === "string" && /^v[12](\.[0-9]+)?$/.test(parsed.edition)) {
      edition = parsed.edition;
    }
    return {
      key: rawValue,
      version: isV1 ? 1 : 2,
      alg: typeof parsed?.alg === "string" ? parsed.alg : (isV1 ? "ed25519" : null),
      edition,
      deepLink: `universal-like-button://license/${rawValue}`,
    };
  }
  return null;
}

export function mountLicenseActivation({ doc, win, notice }) {
  const section = doc.getElementById("license-activation");
  if (!section) return;
  const heading = doc.getElementById("license-activation-heading");
  const baseHeadingText = heading?.textContent?.trim() || demoMessage(doc, "license.baseHeading");
  const openLink = doc.getElementById("license-activation-open");
  const copyButton = doc.getElementById("license-activation-copy");
  const keyCode = doc.getElementById("license-activation-key");
  let activeKey = null;

  function render() {
    const parsed = parseLicenseFragment(win.location.hash);
    if (!parsed) {
      activeKey = null;
      section.hidden = true;
      openLink?.removeAttribute("href");
      if (keyCode) keyCode.textContent = "";
      return;
    }
    activeKey = parsed.key;
    if (heading) {
      heading.textContent = parsed.edition ? `${baseHeadingText} (${parsed.edition})` : baseHeadingText;
    }
    if (openLink) openLink.href = parsed.deepLink;
    if (keyCode) keyCode.textContent = parsed.key;
    section.hidden = false;
  }

  copyButton?.addEventListener("click", async () => {
    if (!activeKey) return;
    try {
      if (win?.navigator?.clipboard?.writeText) {
        await win.navigator.clipboard.writeText(activeKey);
        notice?.show(demoMessage(doc, "license.copied"));
        return;
      }
    } catch {
      // Clipboard API unavailable; fall back to selecting the key text.
    }
    notice?.show(demoMessage(doc, "license.copyFallback"));
  });

  win.addEventListener("hashchange", render);
  render();
}
