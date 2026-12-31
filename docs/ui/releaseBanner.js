// Populates download links, checkout status, system requirements, and version labels from docs/release.js.

import { release } from "../release.js";

function releaseNotesForLang(langAttr, version, system, releaseData) {
  const lang = (langAttr || "en").toLowerCase();
  if (lang.startsWith("zh-hans")) {
    const req = `版本 ${version} 需要 macOS ${system} 或更高版本。`;
    return {
      diskImageAddress: releaseData.diskImageAddress ? `${req}已签名并经过公证。` : `${req}已签名版本尚未发布。`,
      extensionAddress: releaseData.extensionAddress ? "来自 Chrome 应用商店。" : "即将在 Chrome 应用商店上架。",
      checkoutAddress: releaseData.checkoutAddress
        ? `$19 一次性解锁（macOS ${system} 或更高版本）。以离线个人密钥交付。`
        : `即将开放 · $19 一次性解锁（macOS ${system} 或更高版本）`,
    };
  }
  if (lang.startsWith("zh-hant")) {
    const req = `版本 ${version} 需要 macOS ${system} 或以上版本。`;
    return {
      diskImageAddress: releaseData.diskImageAddress ? `${req}已簽署並經過公證。` : `${req}已簽署版本尚未發布。`,
      extensionAddress: releaseData.extensionAddress ? "來自 Chrome 線上應用程式商店。" : "即將在 Chrome 線上應用程式商店上架。",
      checkoutAddress: releaseData.checkoutAddress
        ? `$19 一次解鎖（macOS ${system} 或以上版本）。以離線個人金鑰交付。`
        : `即將開放 · $19 一次解鎖（macOS ${system} 或以上版本）`,
    };
  }
  if (lang.startsWith("es")) {
    const req = `La versión ${version} requiere macOS ${system} o posterior.`;
    return {
      diskImageAddress: releaseData.diskImageAddress
        ? `${req} Firmada y notarizada.`
        : `${req} La compilación firmada aún no está publicada.`,
      extensionAddress: releaseData.extensionAddress ? "Desde Chrome Web Store." : "Próximamente en Chrome Web Store.",
      checkoutAddress: releaseData.checkoutAddress
        ? `Pago único de $19 (macOS ${system} o posterior). Se entrega como clave personal sin conexión.`
        : `Próximamente · Pago único de $19 (macOS ${system} o posterior)`,
    };
  }
  if (lang.startsWith("vi")) {
    const req = `Phiên bản ${version} cần macOS ${system} trở lên.`;
    return {
      diskImageAddress: releaseData.diskImageAddress
        ? `${req} Đã ký và công chứng.`
        : `${req} Bản dựng đã ký chưa được phát hành.`,
      extensionAddress: releaseData.extensionAddress ? "Từ Chrome Web Store." : "Sắp có trên Chrome Web Store.",
      checkoutAddress: releaseData.checkoutAddress
        ? `Trả một lần $19 (macOS ${system} trở lên). Giao bằng khóa cá nhân ngoại tuyến.`
        : `Sắp mở bán · Trả một lần $19 (macOS ${system} trở lên)`,
    };
  }
  const requirement = `Version ${version} needs macOS ${system} or later.`;
  return {
    diskImageAddress: releaseData.diskImageAddress
      ? `${requirement} Signed and notarized.`
      : `${requirement} The signed build is not published yet.`,
    extensionAddress: releaseData.extensionAddress ? "From the Chrome Web Store." : "Chrome Web Store listing coming soon.",
    checkoutAddress: releaseData.checkoutAddress
      ? `One-time $19 unlock (macOS ${system} or later). Delivered as an offline personal key.`
      : `Opening soon · One-time $19 unlock (macOS ${system} or later).`,
  };
}

export function renderRelease(doc, releaseData = release) {
  const system = releaseData.minimumSystemVersion.replace(/\.0$/, "");
  const notes = releaseNotesForLang(doc?.documentElement?.lang, releaseData.version, system, releaseData);
  for (const link of doc.querySelectorAll("[data-release-link]")) {
    const address = releaseData[link.dataset.releaseLink];
    if (address) {
      link.setAttribute("href", address);
      link.removeAttribute("aria-disabled");
      link.removeAttribute("role");
      link.hidden = false;
    } else if (link.dataset.releaseLink === "sourceAddress") {
      link.hidden = true;
    } else {
      link.removeAttribute("href");
      link.setAttribute("role", "link");
      link.setAttribute("aria-disabled", "true");
    }
  }
  for (const note of doc.querySelectorAll("[data-release-note]")) {
    const key = note.dataset.releaseNote;
    note.textContent = notes[key] ?? "";
    note.dataset.releaseState = releaseData[key] ? "published" : "unpublished";
  }
  for (const text of doc.querySelectorAll("[data-release-text=version]")) text.textContent = releaseData.version;
}
