// Seed captures shown initially on the demonstration page.

export const BROWSER_CAPTURE = {
  kind: "images",
  title: "Sailing at noon",
  fileName: "sailboat.svg",
  source: "example.com",
  address: "https://example.com/sailing",
  picture: "samples/sailboat.svg",
};

/** A few items saved a little while ago, so the folders and the history show what they hold. */
export function saveExamples(store, now = new Date()) {
  const minutesAgo = (minutes) => new Date(now.getTime() - minutes * 60000);
  store.save("bookmark", { kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons", source: "Safari" }, minutesAgo(47));
  store.save(
    "heart",
    { kind: "images", title: "Mountains at dawn", fileName: "mountains.svg", source: "Safari", picture: "samples/mountains.svg" },
    minutesAgo(21),
  );
  store.save("thumbs-up", { kind: "text", text: "Things to read on the train", source: "Notes" }, minutesAgo(6));
}
