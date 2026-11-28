// Seed captures and simulated browser capture scenes shown on the demonstration page.

export const BROWSER_CAPTURE = {
  kind: "images",
  title: "Sailing at noon",
  fileName: "sailboat.svg",
  source: "example.com",
  address: "https://example.com/sailing",
  picture: "samples/sailboat.svg",
};

/**
 * Interactive browser scenes demonstrating candidate detection and chip switching
 * across media+links, fenced code blocks, and arXiv research papers.
 */
export const BROWSER_SCENES = [
  {
    id: "picture",
    label: "Linked photo",
    address: "example.com/sailing",
    menuHeading: "Save image",
    candidates: [
      {
        id: "image",
        label: "Image",
        detail: "480×320",
        heading: "Save image",
        capture: BROWSER_CAPTURE,
      },
      {
        id: "link",
        label: "Link",
        detail: "example.com",
        heading: "Save link",
        capture: {
          kind: "links",
          title: "Sailing log — example.com",
          address: "https://example.com/sailing",
          source: "example.com",
        },
      },
      {
        id: "page",
        label: "Page",
        detail: "example.com",
        heading: "Save page",
        capture: {
          kind: "links",
          title: "Sailing at noon",
          address: "https://example.com/sailing",
          source: "example.com",
        },
      },
    ],
  },
  {
    id: "code",
    label: "Code block",
    address: "docs.example.org/swift",
    menuHeading: "Save code",
    candidates: [
      {
        id: "code",
        label: "Code",
        detail: "swift",
        heading: "Save code",
        capture: {
          kind: "text",
          title: "swift snippet",
          text: "```swift\nlet folder = store.folder(for: reaction)\n```",
          source: "docs.example.org",
        },
      },
      {
        id: "page",
        label: "Page",
        detail: "docs.example.org",
        heading: "Save page",
        capture: {
          kind: "links",
          title: "Store layout guide",
          address: "https://docs.example.org/swift",
          source: "docs.example.org",
        },
      },
    ],
  },
  {
    id: "paper",
    label: "arXiv paper",
    address: "arxiv.org/abs/2401.12345",
    menuHeading: "Save paper",
    candidates: [
      {
        id: "paper",
        label: "Paper",
        detail: "arXiv:2401.12345",
        heading: "Save paper",
        capture: {
          kind: "text",
          title: "Local-First Archival Systems",
          text: "Local-First Archival Systems\nAda Lovelace, Alan Kay\n\nPlain filesystem directories offer durable personal archives.",
          source: "arxiv.org",
        },
      },
      {
        id: "pdf",
        label: "PDF",
        detail: "2401.12345.pdf",
        heading: "Save PDF",
        capture: {
          kind: "links",
          title: "Local-First Archival Systems (PDF)",
          address: "https://arxiv.org/pdf/2401.12345.pdf",
          source: "arxiv.org",
        },
      },
      {
        id: "page",
        label: "Page",
        detail: "arxiv.org",
        heading: "Save page",
        capture: {
          kind: "links",
          title: "arXiv:2401.12345",
          address: "https://arxiv.org/abs/2401.12345",
          source: "arxiv.org",
        },
      },
    ],
  },
];

/** A few items saved a little while ago, so the folders and the history show what they hold. */
export function saveExamples(store, now = new Date()) {
  const startOfDay = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const elapsedMs = Math.max(0, now.getTime() - startOfDay);
  const maxSpanMs = 47 * 60000;
  const scale = elapsedMs >= maxSpanMs ? 1 : elapsedMs / maxSpanMs;
  const minutesAgo = (minutes) =>
    new Date(now.getTime() - Math.min(elapsedMs, Math.floor(minutes * 60000 * scale)));
  store.save("bookmark", { kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons", source: "Chrome" }, minutesAgo(47));
  store.save(
    "heart",
    { kind: "images", title: "Mountains at dawn", fileName: "mountains.svg", source: "Chrome", picture: "samples/mountains.svg" },
    minutesAgo(21),
  );
  store.save("thumbs-up", { kind: "text", text: "Things to read on the train", source: "Notes" }, minutesAgo(6));
}
