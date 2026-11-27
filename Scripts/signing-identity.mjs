// SPDX-License-Identifier: MIT
// Prints the identity a development build of the application is signed with, for
// `xcodebuild ... APPLE_SIGNING_IDENTITY="$(node Scripts/signing-identity.mjs)"`:
// APPLE_SIGNING_IDENTITY's certificate, or the keychain's first Apple Development one.
// Fails, saying why, when there is none.
//
// Usage:
//   node Scripts/signing-identity.mjs

import path from "node:path";
import { pathToFileURL } from "node:url";

import { parseCommandLineOptions } from "./lib/commandLine.mjs";
import { developmentSigning, readCodeSigningIdentities } from "./lib/signing.mjs";

export const COMMAND_LINE_OPTIONS = {};
export const USAGE = "Usage: node Scripts/signing-identity.mjs";

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  parseCommandLineOptions(process.argv.slice(2), COMMAND_LINE_OPTIONS, USAGE);
  const identities = process.env.APPLE_SIGNING_IDENTITY?.trim() === "-" ? [] : await readCodeSigningIdentities();
  const signing = developmentSigning({ environment: process.env, identities });
  console.log(signing.identity);
}
