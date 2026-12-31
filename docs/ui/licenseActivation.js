// Client-side-only license activation banner rendered from the URL fragment (`#license=ULB1...`).
// The fragment after `#` is never sent over HTTP; clicking the button opens the macOS app locally.

const LICENSE_KEY_PATTERN = /^ULB1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
const MAXIMUM_LICENSE_KEY_LENGTH = 2048;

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
    if (
      rawValue.length === 0 ||
      rawValue.length > MAXIMUM_LICENSE_KEY_LENGTH ||
      !LICENSE_KEY_PATTERN.test(rawValue)
    ) {
      return null;
    }
    let edition = null;
    try {
      const payloadSegment = rawValue.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      const padded = payloadSegment + "=".repeat((4 - (payloadSegment.length % 4)) % 4);
      const parsed = JSON.parse(atob(padded));
      if (typeof parsed?.edition === "string" && /^v[12](\.[0-9]+)?$/.test(parsed.edition)) {
        edition = parsed.edition;
      }
    } catch {
      // Fall back to generic Pro wording if payload metadata cannot be previewed.
    }
    return {
      key: rawValue,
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
  const baseHeadingText = heading?.textContent?.trim() || "Activate Universal Like Button Pro";
  const openLink = doc.getElementById("license-activation-open");
  const copyButton = doc.getElementById("license-activation-copy");
  const keyCode = doc.getElementById("license-activation-key");
  let activeKey = null;

  function licenseCopyNotices() {
    const lang = (doc?.documentElement?.lang || "en").toLowerCase();
    if (lang.startsWith("zh-hans")) {
      return {
        copied: "许可证密钥已复制。请在“设置 → 通用 → 许可证”中粘贴。",
        fallback: "请选择并复制上面的密钥，然后在“设置 → 通用 → 许可证”中粘贴。",
      };
    }
    if (lang.startsWith("zh-hant")) {
      return {
        copied: "已複製授權金鑰。請在「設定 → 一般 → 授權」中貼上。",
        fallback: "請選取並複製上方的金鑰，然後在「設定 → 一般 → 授權」中貼上。",
      };
    }
    if (lang.startsWith("es")) {
      return {
        copied: "Clave de licencia copiada. Pégala en Configuración → General → Licencia.",
        fallback: "Selecciona y copia la clave de arriba, luego pégala en Configuración → General → Licencia.",
      };
    }
    if (lang.startsWith("vi")) {
      return {
        copied: "Đã sao chép khóa giấy phép. Dán vào Cài đặt → Chung → Giấy phép.",
        fallback: "Hãy chọn và sao chép khóa ở trên, rồi dán vào Cài đặt → Chung → Giấy phép.",
      };
    }
    return {
      copied: "License key copied. Paste it in Settings → General → License.",
      fallback: "Select and copy the key above, then paste it in Settings → General → License.",
    };
  }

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
    const msgs = licenseCopyNotices();
    try {
      if (win?.navigator?.clipboard?.writeText) {
        await win.navigator.clipboard.writeText(activeKey);
        notice?.show(msgs.copied);
        return;
      }
    } catch {
      // Clipboard API unavailable; fall back to selecting the key text.
    }
    notice?.show(msgs.fallback);
  });

  win.addEventListener("hashchange", render);
  render();
}
