// What the page offers for download. An address that is null is not published yet:
// the page then shows its control as unavailable and says so, and never invents a link.
export const release = {
  /** The application's version, as CFBundleShortVersionString in project.yml. */
  version: "0.6.0",
  /** The earliest macOS the application runs on, as the deployment target in project.yml. */
  minimumSystemVersion: "14.0",
  /** Where the latest published notarized disk image is downloaded from. */
  diskImageAddress: "https://github.com/fluffyrabbot/ulb/releases/download/v0.6.0/UniversalLikeButton-0.6.0.dmg",
  /** The extension's page in the Chrome Web Store. */
  extensionAddress: null,
  /** The public source repository. */
  sourceAddress: "https://github.com/fluffyrabbot/ulb",
  /** Where the Pro license checkout opens. */
  checkoutAddress: null,
};
