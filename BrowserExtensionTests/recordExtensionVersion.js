// Raises the extension's version when its files have changed since the last record, so
// that an unpacked copy loaded in a browser reloads itself. Run it once a change to the
// extension is complete and its tests pass, never in the middle of one: the browser loads
// whatever is on disk when the version changes.

import { recordExtensionVersion } from "./extensionVersion.js";

const { version, isNew } = await recordExtensionVersion();
console.log(isNew ? `The extension is now version ${version}.` : `The extension is unchanged since version ${version}.`);
