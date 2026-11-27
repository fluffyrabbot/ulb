// SPDX-License-Identifier: MIT
// Which identity signs the application, configured from environment variables:
// APPLE_SIGNING_IDENTITY, APPLE_TEAM_ID, and APPLE_NOTARY_PROFILE.
// A development build signs with APPLE_SIGNING_IDENTITY, or when unset with the
// first Apple Development identity in the keychain; a release needs a Developer ID
// Application identity of APPLE_TEAM_ID and a stored notarytool profile. Nothing is ever
// signed ad hoc unless APPLE_SIGNING_IDENTITY=- is explicitly passed for local dev.

import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

export const DEVELOPER_ID_PREFIX = "Developer ID Application:";
export const APPLE_DEVELOPMENT_PREFIX = "Apple Development:";

/** Reads the valid code-signing identities from `security find-identity -v -p codesigning` output. */
export function parseCodeSigningIdentities(output) {
  const identities = [];
  for (const line of String(output).split("\n")) {
    const match = /^\s*\d+\)\s+([0-9A-F]{40})\s+"(.+)"\s*$/.exec(line);
    if (match) identities.push({ hash: match[1], name: match[2] });
  }
  return identities;
}

/** The valid code-signing identities in the keychains this user searches. */
export async function readCodeSigningIdentities() {
  const { stdout } = await execFileAsync("security", ["find-identity", "-v", "-p", "codesigning"]);
  return parseCodeSigningIdentities(stdout);
}

function environmentValue(environment, name) {
  const value = environment[name];
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;
}

/** The identities whose name is `name` exactly, or whose hash it is. */
function identitiesNamed(identities, name) {
  return identities.filter((identity) => identity.name === name || identity.hash === name.toUpperCase());
}

/**
 * The signing of a development build: `{ identity, name, team, timestamp: false }`, where
 * `identity` is the certificate's hash, so that two certificates of one name are no
 * ambiguity. Throws, naming the variable, when no identity can sign.
 */
export function developmentSigning({ environment = process.env, identities }) {
  const named = environmentValue(environment, "APPLE_SIGNING_IDENTITY");
  const team = environmentValue(environment, "APPLE_TEAM_ID");
  if (named === "-") return { identity: "-", name: "Ad hoc", team: undefined, timestamp: false };
  if (named) {
    const matching = identitiesNamed(identities, named);
    if (matching.length === 0) {
      throw new Error(
        `APPLE_SIGNING_IDENTITY is "${named}", which is no valid identity in the keychain ` +
          "(security find-identity -v -p codesigning).",
      );
    }
    if (matching.length > 1) {
      throw new Error(`APPLE_SIGNING_IDENTITY "${named}" names ${matching.length} identities; give the certificate's hash.`);
    }
    return { identity: matching[0].hash, name: matching[0].name, team, timestamp: false };
  }
  const development = identities.find((identity) => identity.name.startsWith(APPLE_DEVELOPMENT_PREFIX));
  if (!development) {
    throw new Error(
      "APPLE_SIGNING_IDENTITY is unset and the keychain holds no Apple Development identity " +
        "(security find-identity -v -p codesigning). The application is never signed ad hoc automatically: add an " +
        "Apple Development certificate in Xcode > Settings > Accounts, or export APPLE_SIGNING_IDENTITY.",
    );
  }
  // The team is the certificate's own; APPLE_TEAM_ID names the paid team, whose Apple
  // Development certificate this need not be.
  return { identity: development.hash, name: development.name, team: undefined, timestamp: false };
}

/**
 * What stops a release before it builds, each said as what to do; empty when nothing does.
 * `notaryProfileProblem` is what notarytool said of APPLE_NOTARY_PROFILE, or null when the
 * profile is stored.
 */
export function releaseSigningProblems({ environment = process.env, identities, notaryProfileProblem }) {
  const problems = [];
  const named = environmentValue(environment, "APPLE_SIGNING_IDENTITY");
  const team = environmentValue(environment, "APPLE_TEAM_ID");
  const notaryProfile = environmentValue(environment, "APPLE_NOTARY_PROFILE");

  if (!named) {
    problems.push(`APPLE_SIGNING_IDENTITY is unset; a release is signed with "${DEVELOPER_ID_PREFIX} <name> (<APPLE_TEAM_ID>)".`);
  } else if (!named.startsWith(DEVELOPER_ID_PREFIX)) {
    problems.push(`APPLE_SIGNING_IDENTITY is "${named}"; a release is signed with a "${DEVELOPER_ID_PREFIX}" identity.`);
  } else {
    const matching = identitiesNamed(identities, named);
    if (matching.length === 0) {
      problems.push(`APPLE_SIGNING_IDENTITY "${named}" is no valid identity in the keychain (security find-identity -v -p codesigning).`);
    } else if (matching.length > 1) {
      problems.push(`APPLE_SIGNING_IDENTITY "${named}" names ${matching.length} identities in the keychain; remove the expired ones.`);
    }
  }

  if (!team) {
    problems.push("APPLE_TEAM_ID is unset; it is the ten-character team ID from developer.apple.com > Membership.");
  } else if (!/^[A-Z0-9]{10}$/.test(team)) {
    problems.push(`APPLE_TEAM_ID is "${team}", which is no ten-character team ID.`);
  } else if (named?.startsWith(DEVELOPER_ID_PREFIX) && !named.endsWith(`(${team})`)) {
    problems.push(`APPLE_SIGNING_IDENTITY "${named}" is not of the team APPLE_TEAM_ID names (${team}).`);
  }

  if (!notaryProfile) {
    problems.push('APPLE_NOTARY_PROFILE is unset; it names the profile stored by "xcrun notarytool store-credentials".');
  } else if (notaryProfileProblem) {
    problems.push(`APPLE_NOTARY_PROFILE "${notaryProfile}" cannot be used: ${notaryProfileProblem}`);
  }
  return problems;
}

/** What notarytool says is wrong with the stored profile `profile`, or null when it can use it. */
export async function notaryProfileProblem(profile) {
  if (!profile) return null;
  try {
    await execFileAsync("xcrun", ["notarytool", "history", "--keychain-profile", profile, "--output-format", "json"]);
    return null;
  } catch (error) {
    const said = `${error.stderr ?? ""}${error.stdout ?? ""}`.trim().split("\n")[0];
    return said || error.message;
  }
}

/**
 * The signing of a release, `{ identity, name, team, timestamp: true, notaryProfile }`, for
 * an environment of which `releaseSigningProblems` found nothing to say.
 */
export function releaseSigning({ environment = process.env, identities }) {
  const problems = releaseSigningProblems({ environment, identities });
  if (problems.length) throw new Error(problems.join("\n"));
  const [identity] = identitiesNamed(identities, environmentValue(environment, "APPLE_SIGNING_IDENTITY"));
  return {
    identity: identity.hash,
    name: identity.name,
    team: environmentValue(environment, "APPLE_TEAM_ID"),
    timestamp: true,
    notaryProfile: environmentValue(environment, "APPLE_NOTARY_PROFILE"),
  };
}
