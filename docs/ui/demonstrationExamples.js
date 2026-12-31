// Seed captures and simulated browser capture scenes shown on the demonstration page.

export const BROWSER_CAPTURE = {
  kind: "images",
  title: "Under the Wave off Kanagawa",
  fileName: "great-wave.jpg",
  source: "artic.edu",
  address: "https://www.artic.edu/artworks/24645",
  picture: new URL("../samples/great-wave.jpg", import.meta.url).href,
};

/**
 * Interactive browser scenes demonstrating candidate detection and chip switching
 * across media+links, fenced code blocks, and arXiv research papers.
 */
export const BROWSER_SCENES = [
  {
    id: "picture",
    label: "Linked photo",
    address: "artic.edu/artworks/24645",
    menuHeading: "Save image",
    candidates: [
      {
        id: "image",
        label: "Image",
        detail: "720×493",
        heading: "Save image",
        capture: BROWSER_CAPTURE,
      },
      {
        id: "link",
        label: "Link",
        detail: "artic.edu",
        heading: "Save link",
        capture: {
          kind: "links",
          title: "The Great Wave — Art Institute of Chicago",
          address: "https://www.artic.edu/artworks/24645",
          source: "artic.edu",
        },
      },
      {
        id: "page",
        label: "Page",
        detail: "artic.edu",
        heading: "Save page",
        capture: {
          kind: "links",
          title: "Under the Wave off Kanagawa",
          address: "https://www.artic.edu/artworks/24645",
          source: "artic.edu",
        },
      },
    ],
  },
  {
    id: "code",
    label: "Code block",
    address: "developer.mozilla.org/en-US/docs/Web/CSS/text-wrap",
    menuHeading: "Save code",
    candidates: [
      {
        id: "code",
        label: "Code",
        detail: "css",
        heading: "Save code",
        capture: {
          kind: "text",
          title: "css snippet",
          text: "```css\nh1 { text-wrap: balance; }\n```",
          source: "developer.mozilla.org",
        },
      },
      {
        id: "page",
        label: "Page",
        detail: "developer.mozilla.org",
        heading: "Save page",
        capture: {
          kind: "links",
          title: "text-wrap — CSS | MDN",
          address: "https://developer.mozilla.org/en-US/docs/Web/CSS/text-wrap",
          source: "developer.mozilla.org",
        },
      },
    ],
  },
  {
    id: "paper",
    label: "arXiv paper",
    address: "arxiv.org/abs/2305.07324",
    menuHeading: "Save paper",
    candidates: [
      {
        id: "paper",
        label: "Paper",
        detail: "arXiv:2305.07324",
        heading: "Save paper",
        capture: {
          kind: "text",
          title: "Penguin huddling: a continuum model",
          text: "Penguin huddling: a continuum model\nSamuel J. Harris, N. R. McDonald\n\nIrrespective of the starting shape, penguin huddles in a cold wind evolve into an egg-like steady shape.",
          source: "arxiv.org",
        },
      },
      {
        id: "pdf",
        label: "PDF",
        detail: "2305.07324.pdf",
        heading: "Save PDF",
        capture: {
          kind: "links",
          title: "Penguin huddling: a continuum model (PDF)",
          address: "https://arxiv.org/pdf/2305.07324.pdf",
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
          title: "arXiv:2305.07324",
          address: "https://arxiv.org/abs/2305.07324",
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
  store.save(
    "bookmark",
    {
      kind: "links",
      title: "List of unusual units of measurement",
      address: "https://en.wikipedia.org/wiki/List_of_unusual_units_of_measurement",
      source: "en.wikipedia.org",
    },
    minutesAgo(47),
  );
  store.save(
    "heart",
    {
      kind: "images",
      title: "Cosmic Cliffs, Carina Nebula",
      fileName: "cosmic-cliffs.jpg",
      source: "science.nasa.gov",
      address: "https://science.nasa.gov/asset/webb/cosmic-cliffs-in-the-carina-nebula/",
      picture: new URL("../samples/cosmic-cliffs.jpg", import.meta.url).href,
    },
    minutesAgo(21),
  );
  store.save(
    "thumbs-up",
    { kind: "text", text: "Brown the butter until it smells like toasted hazelnuts", source: "Notes" },
    minutesAgo(6),
  );
}
