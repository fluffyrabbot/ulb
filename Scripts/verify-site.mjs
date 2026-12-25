#!/usr/bin/env node
// SPDX-License-Identifier: MIT
// Verifies Universal Like Button's website, release metadata, extension permission
// disclosures, legal URLs, company-site publication pin, and Business Ontology fleet audit.
//
// Modeled on MeshPane's tools/verify_meshpane_site.py.

import { execFile } from "node:child_process";
import { access, lstat, mkdtemp, readdir, readFile, rm, symlink } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

export const SITE_URL = "https://memorysynchub.com/universal-like-button/";
export const APPCAST_URL = "https://github.com/fluffyrabbot/ulb/releases/latest/download/appcast.xml";
export const APPROVED_EMAILS = new Set(["info@memorysynchub.com", "licenses@memorysynchub.com"]);
const EMAIL_PATTERN = /[\w.!#$%&'*+/=?^{|}~-]+@[\w-]+(?:\.[\w-]+)+/gi;
const REQUEST_TIMEOUT_MS = 20_000;
const USER_AGENT = "ULB-Site-Verifier/1.0";

const PERMISSION_DISCLOSURE_TERMS = {
  contextMenus: [/right-click/i, /context\s*menu/i, /contextMenus/i],
  nativeMessaging: [/nativeMessaging/i, /native\s+messaging/i, /reach\s+the\s+app/i, /Mac\s+app/i],
  activeTab: [/activeTab/i],
  scripting: [/scripting/i, /inject/i, /on-demand/i, /Save image behind link/i],
  alarms: [/alarms?/i, /retry/i, /periodic/i],
  storage: [/storage/i, /store\s+a\s+reaction\s+in\s+your\s+browser/i, /browser\s+storage/i],
};

const SITE_DISCLOSURE_TERMS = [
  { label: "X", pattern: /\bX\b/ },
  { label: "YouTube", pattern: /YouTube/i },
  { label: "Reddit", pattern: /Reddit/i },
  { label: "GitHub", pattern: /GitHub/i },
  { label: "Bluesky", pattern: /Bluesky/i },
  { label: "Pinterest", pattern: /Pinterest/i },
  { label: "Discord", pattern: /Discord/i },
];

function decodeHtmlEntities(input) {
  return input
    .replaceAll("&amp;", "&")
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&quot;", '"')
    .replaceAll("&#39;", "'")
    .replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)))
    .replace(/&#x([0-9a-f]+);/gi, (_, code) => String.fromCodePoint(parseInt(code, 16)));
}

function stripTags(html) {
  return decodeHtmlEntities(html.replace(/<script[\s\S]*?<\/script>/gi, " ").replace(/<style[\s\S]*?<\/style>/gi, " ").replace(/<[^>]+>/g, " "));
}

function extractElementById(html, id) {
  const startMatch = new RegExp(`<section[^>]*\\bid="${id}"[^>]*>`, "i").exec(html);
  if (!startMatch) return null;
  const startIndex = startMatch.index;
  const endIndex = html.indexOf("</section>", startIndex);
  return endIndex >= 0 ? html.slice(startIndex, endIndex + "</section>".length) : html.slice(startIndex);
}

async function exists(targetPath) {
  try {
    await access(targetPath);
    return true;
  } catch {
    return false;
  }
}

async function filesUnder(directory) {
  const results = [];
  async function walk(current) {
    const entries = await readdir(current, { withFileTypes: true });
    for (const entry of entries) {
      const fullPath = path.join(current, entry.name);
      if (entry.isDirectory()) {
        await walk(fullPath);
      } else if (entry.isFile()) {
        results.push(fullPath);
      }
    }
  }
  await walk(directory);
  return results.sort();
}

export function parseLegalUrls(postureText, posturePath = "docs/business-posture.md") {
  const frontmatterMatch = /^\uFEFF?---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(postureText);
  if (!frontmatterMatch) throw new Error(`${posturePath}: missing YAML frontmatter`);
  const entryMatch = /^legal_urls:[ \t]*(.+)$/m.exec(frontmatterMatch[1]);
  if (!entryMatch) throw new Error(`${posturePath}: missing legal_urls in YAML frontmatter`);
  const urls = JSON.parse(entryMatch[1]);
  if (!Array.isArray(urls) || !urls.every((url) => typeof url === "string")) {
    throw new Error(`${posturePath}: legal_urls must be a JSON array of URL strings`);
  }
  for (const rawUrl of urls) {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== "https:") {
      throw new Error(`${posturePath}: legal URL must use https: ${rawUrl}`);
    }
  }
  for (const required of ["/privacy", "/terms", "/support"]) {
    if (!urls.some((url) => new URL(url).pathname === required)) {
      throw new Error(`${posturePath}: legal_urls must include https://memorysynchub.com${required}`);
    }
  }
  return urls;
}

export function parseProjectVersion(projectYmlText) {
  const lines = projectYmlText.split(/\r?\n/);
  let inTargets = false;
  let inMainTarget = false;
  for (const line of lines) {
    if (/^targets:\s*$/.test(line)) {
      inTargets = true;
      continue;
    }
    if (inTargets && /^[A-Za-z]/.test(line)) {
      break;
    }
    if (!inTargets) continue;
    if (/^  UniversalLikeButton:\s*$/.test(line)) {
      inMainTarget = true;
      continue;
    }
    if (inMainTarget && /^  [A-Za-z0-9_]+:\s*$/.test(line)) {
      break;
    }
    if (inMainTarget) {
      const match = /CFBundleShortVersionString:\s*["']?([^"'\s]+)["']?/.exec(line);
      if (match) return match[1];
    }
  }
  throw new Error("project.yml: could not find CFBundleShortVersionString for UniversalLikeButton");
}

export function auditEmails(content, label) {
  const variants = [content];
  try {
    variants.push(decodeURIComponent(decodeHtmlEntities(content)));
  } catch {
    variants.push(decodeHtmlEntities(content));
  }
  const unexpected = new Set();
  for (const text of variants) {
    const matches = text.toLowerCase().match(EMAIL_PATTERN) ?? [];
    for (const address of matches) {
      if (!APPROVED_EMAILS.has(address)) unexpected.add(address);
    }
  }
  if (unexpected.size > 0) {
    throw new Error(`${label}: contains unapproved email address(es): ${[...unexpected].sort().join(", ")}`);
  }
  const mailtoPattern = /href\s*=\s*["']\s*mailto:([^"']+)["']/gi;
  let mailtoMatch;
  while ((mailtoMatch = mailtoPattern.exec(content)) !== null) {
    const address = decodeURIComponent(mailtoMatch[1].split("?")[0]).trim().toLowerCase();
    if (!APPROVED_EMAILS.has(address)) {
      throw new Error(`${label}: contains unapproved mailto link: ${address}`);
    }
  }
}

export function auditPrivacyDisclosures(html, manifest, label = "docs/index.html") {
  const privacySection = extractElementById(html, "privacy");
  if (!privacySection) {
    throw new Error(`${label}: missing #privacy section`);
  }
  const text = stripTags(privacySection);
  const fullText = stripTags(html);

  const missingPermissions = [];
  for (const permission of manifest.permissions ?? []) {
    const patterns = PERMISSION_DISCLOSURE_TERMS[permission];
    if (!patterns) {
      if (!new RegExp(permission, "i").test(text)) missingPermissions.push(permission);
      continue;
    }
    if (!patterns.some((pattern) => pattern.test(text))) {
      missingPermissions.push(permission);
    }
  }
  if (missingPermissions.length > 0) {
    throw new Error(
      `${label}: #privacy does not disclose BrowserExtension/manifest.json permission(s): ${missingPermissions.join(", ")}`,
    );
  }

  if ((manifest.optional_host_permissions ?? []).length > 0) {
    if (!/all\s+sites|optional_host_permissions|other\s+sites/i.test(text)) {
      throw new Error(`${label}: #privacy does not disclose optional all-sites host permissions`);
    }
  }

  if ((manifest.host_permissions ?? []).some((host) => host.includes("cdn.syndication.twimg.com"))) {
    if (!/syndication|embedding\s+service|streamed\s+video/i.test(text)) {
      throw new Error(`${label}: #privacy does not disclose X syndication/video embedding host permission`);
    }
  }

  if (manifest.incognito === "not_allowed" && !/incognito|private\s+windows?/i.test(text)) {
    throw new Error(`${label}: #privacy does not disclose incognito: not_allowed`);
  }

  const missingSites = SITE_DISCLOSURE_TERMS.filter(({ pattern }) => !pattern.test(fullText)).map(({ label: name }) => name);
  if (missingSites.length > 0) {
    throw new Error(`${label}: missing disclosure for supported site(s): ${missingSites.join(", ")}`);
  }
}

export function validateReleaseMetadata(release, projectVersion) {
  if (release.version !== projectVersion) {
    throw new Error(`docs/release.js version (${release.version}) does not match project.yml (${projectVersion})`);
  }
  if (release.diskImageAddress !== null) {
    const parsed = new URL(release.diskImageAddress);
    if (parsed.protocol !== "https:") {
      throw new Error(`docs/release.js diskImageAddress must use https: ${release.diskImageAddress}`);
    }
    const expected = `https://github.com/fluffyrabbot/ulb/releases/download/v${release.version}/UniversalLikeButton-${release.version}.dmg`;
    if (release.diskImageAddress !== expected) {
      throw new Error(`docs/release.js diskImageAddress (${release.diskImageAddress}) does not match ${expected}`);
    }
  }
}

async function verifyPublication(repo, companySite) {
  const manifestPath = path.join(companySite, "content", "subsites.json");
  if (!(await exists(manifestPath))) {
    throw new Error(`Missing company site manifest: ${manifestPath} (use --skip-publication to omit)`);
  }
  const subsites = JSON.parse(await readFile(manifestPath, "utf8"));
  const entry = subsites.find((item) => item?.address === "/universal-like-button/");
  if (!entry) {
    throw new Error(`${manifestPath}: no /universal-like-button/ subsite entry`);
  }
  if (entry.directory !== "docs") {
    throw new Error(`${manifestPath}: /universal-like-button/ directory is ${entry.directory}, expected docs`);
  }
  const expectedRepoPath = path.resolve(companySite, entry.repository);
  const resolvedRepo = path.resolve(repo);
  if (expectedRepoPath !== resolvedRepo) {
    // Allow running from a git worktree whose common repo dir matches the configured repository.
    const { stdout: repoCommon } = await execFileAsync("git", ["-C", resolvedRepo, "rev-parse", "--git-common-dir"]);
    const { stdout: expectedCommon } = await execFileAsync("git", ["-C", expectedRepoPath, "rev-parse", "--git-common-dir"]);
    if (path.resolve(resolvedRepo, repoCommon.trim()) !== path.resolve(expectedRepoPath, expectedCommon.trim())) {
      throw new Error(
        `${manifestPath}: /universal-like-button/ points to ${expectedRepoPath}/${entry.directory}, not ${resolvedRepo}/docs`,
      );
    }
  }

  const git = async (...args) => {
    const { stdout } = await execFileAsync("git", ["-C", resolvedRepo, ...args], { timeout: 30_000 });
    return stdout.trim();
  };
  if (await git("status", "--porcelain", "--", "docs")) {
    throw new Error(`docs/ has uncommitted changes; commit them, then run \`node subsites.mjs pin /universal-like-button/\` in ${companySite}`);
  }
  const pinnedTree = await git("rev-parse", `${entry.commit}:docs`);
  const headTree = await git("rev-parse", "HEAD:docs");
  if (pinnedTree !== headTree) {
    throw new Error(
      `Company site publishes docs/ at ${entry.commit.slice(0, 12)}, which differs from HEAD; run \`node subsites.mjs pin /universal-like-button/\` in ${companySite}`,
    );
  }
  return `published at ${entry.commit.slice(0, 12)}`;
}

async function verifyFleet(scriptPath, repo) {
  const homeApps = path.resolve(os.homedir(), "apps");
  const resolvedRepo = path.resolve(repo);
  let stdout;
  if (path.dirname(resolvedRepo) === homeApps && path.basename(resolvedRepo) === "ulb") {
    try {
      ({ stdout } = await execFileAsync("node", [scriptPath, "--strict"], {
        env: { ...process.env, APPS_ROOT: homeApps },
        timeout: 60_000,
      }));
    } catch (error) {
      stdout = `${error.stdout ?? ""}\n${error.stderr ?? ""}`;
    }
  } else {
    const tempApps = await mkdtemp(path.join(os.tmpdir(), "ulb-fleet-"));
    try {
      const entries = await readdir(homeApps);
      for (const name of entries) {
        await symlink(path.join(homeApps, name), path.join(tempApps, name === "ulb" ? ".ulb-original" : name));
      }
      await symlink(resolvedRepo, path.join(tempApps, "ulb"));
      try {
        ({ stdout } = await execFileAsync("node", [scriptPath, "--strict"], {
          env: { ...process.env, APPS_ROOT: tempApps },
          timeout: 60_000,
        }));
      } catch (error) {
        stdout = `${error.stdout ?? ""}\n${error.stderr ?? ""}`;
      }
    } finally {
      await rm(tempApps, { recursive: true, force: true });
    }
  }

  const results = {};
  for (const target of ["ulb", "ulb-pro"]) {
    const pattern = new RegExp(`^(?:PASS|GAP|REF)\\s+(?:\\[pilot\\]\\s+)?${target}\\s+\\(`, "m");
    const line = stdout.split(/\r?\n/).find((candidate) => pattern.test(candidate));
    if (!line) throw new Error(`Fleet audit did not report a result for ${target}`);
    if (!line.startsWith("PASS ")) throw new Error(`Fleet audit: ${line}`);
    results[target] = line;
  }
  return results;
}

async function checkHttpOkOrRedirect(url, { allowRedirectOnly = true } = {}) {
  const headResponse = await fetch(url, {
    method: "HEAD",
    redirect: "manual",
    headers: { "User-Agent": USER_AGENT },
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  await headResponse.body?.cancel();
  if (headResponse.status === 200) return headResponse.status;
  if (allowRedirectOnly && [301, 302, 303, 307, 308].includes(headResponse.status)) {
    return headResponse.status;
  }
  // Retry with GET (cancelled immediately after headers) for servers that reject HEAD.
  const getResponse = await fetch(url, {
    method: "GET",
    redirect: allowRedirectOnly ? "manual" : "follow",
    headers: { "User-Agent": USER_AGENT },
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  await getResponse.body?.cancel();
  if (getResponse.status === 200) return getResponse.status;
  if (allowRedirectOnly && [301, 302, 303, 307, 308].includes(getResponse.status)) {
    return getResponse.status;
  }
  throw new Error(`${url}: expected HTTP ${allowRedirectOnly ? "200/302" : "200"}, got ${getResponse.status}`);
}

async function verifyLive({ release, legalUrls }) {
  const checked = [];
  const siteResp = await fetch(SITE_URL, {
    headers: { "User-Agent": USER_AGENT },
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  if (siteResp.status !== 200) {
    throw new Error(`${SITE_URL}: expected HTTP 200, got ${siteResp.status}`);
  }
  const liveHtml = await siteResp.text();
  if (!/\bid=["']pro["']/.test(liveHtml)) {
    throw new Error(`${SITE_URL}: missing #pro anchor`);
  }
  if (!/\bid=["']privacy["']/.test(liveHtml)) {
    throw new Error(`${SITE_URL}: missing #privacy anchor`);
  }
  if (!/\bid=["']install["']/.test(liveHtml)) {
    throw new Error(`${SITE_URL}: missing #install anchor`);
  }
  let hasSetSupport = liveHtml.includes("#set=") || liveHtml.includes("set=");
  if (!hasSetSupport) {
    const sharedSetResp = await fetch(`${SITE_URL}ui/sharedSet.js`, {
      headers: { "User-Agent": USER_AGENT },
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    });
    if (sharedSetResp.status === 200) {
      const js = await sharedSetResp.text();
      hasSetSupport = js.includes("#set=") || js.includes("set=");
    }
  }
  if (!hasSetSupport) {
    throw new Error(`${SITE_URL}: missing #set= shareable reaction set support`);
  }
  auditEmails(liveHtml, SITE_URL);
  checked.push(`${SITE_URL} (200)`);

  if (release.diskImageAddress) {
    const status = await checkHttpOkOrRedirect(release.diskImageAddress);
    checked.push(`${release.diskImageAddress} (${status})`);
  }
  const appcastStatus = await checkHttpOkOrRedirect(APPCAST_URL);
  checked.push(`${APPCAST_URL} (${appcastStatus})`);

  for (const url of legalUrls) {
    const status = await checkHttpOkOrRedirect(url, { allowRedirectOnly: false });
    checked.push(`${url} (${status})`);
  }
  return checked;
}

function parseArguments(argv) {
  const defaultRepo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
  const args = {
    repo: defaultRepo,
    companySite: path.join(os.homedir(), "apps", "memorysynchub-placeholder"),
    skipPublication: false,
    skipFleetAudit: false,
    live: false,
    json: false,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const flag = argv[i];
    if (flag === "--repo") args.repo = path.resolve(argv[++i]);
    else if (flag === "--company-site") args.companySite = path.resolve(argv[++i]);
    else if (flag === "--skip-publication") args.skipPublication = true;
    else if (flag === "--skip-fleet-audit") args.skipFleetAudit = true;
    else if (flag === "--live") args.live = true;
    else if (flag === "--json") args.json = true;
    else if (flag === "--help" || flag === "-h") {
      console.log(
        "Usage: node Scripts/verify-site.mjs [--repo <path>] [--company-site <path>] " +
          "[--skip-publication] [--skip-fleet-audit] [--live] [--json]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown option: ${flag}`);
    }
  }
  return args;
}

async function verify(args) {
  const docsDir = path.join(args.repo, "docs");
  const posturePath = path.join(docsDir, "business-posture.md");
  const indexPath = path.join(docsDir, "index.html");
  const manifestPath = path.join(args.repo, "BrowserExtension", "manifest.json");
  const projectYmlPath = path.join(args.repo, "project.yml");
  const releasePath = path.join(docsDir, "release.js");

  const legalUrls = parseLegalUrls(await readFile(posturePath, "utf8"), posturePath);
  const projectVersion = parseProjectVersion(await readFile(projectYmlPath, "utf8"));
  const { release } = await import(`${pathToFileURL(releasePath).href}?t=${Date.now()}`);
  validateReleaseMetadata(release, projectVersion);

  const html = await readFile(indexPath, "utf8");
  const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
  for (const anchor of ["pro", "privacy", "install"]) {
    if (!new RegExp(`\\bid=["']${anchor}["']`).test(html)) {
      throw new Error(`${indexPath}: missing #${anchor} anchor`);
    }
  }
  auditPrivacyDisclosures(html, manifest, indexPath);

  const textExtensions = new Set([".html", ".js", ".mjs", ".css", ".md", ".txt", ".json", ".svg", ".xml"]);
  for (const file of await filesUnder(docsDir)) {
    const info = await lstat(file);
    if (!info.isFile()) continue;
    if (!textExtensions.has(path.extname(file).toLowerCase())) continue;
    auditEmails(await readFile(file, "utf8"), path.relative(args.repo, file));
  }

  const summary = {
    version: release.version,
    diskImageAddress: release.diskImageAddress,
    legalUrls,
    publication: args.skipPublication ? "skipped" : await verifyPublication(args.repo, args.companySite),
    fleet: "skipped",
    live: null,
  };

  const fleetScript = path.join(os.homedir(), "apps", "businessontology", "scripts", "audit-fleet.mjs");
  if (!args.skipFleetAudit) {
    if (!(await exists(fleetScript))) {
      throw new Error(`Missing fleet auditor: ${fleetScript} (use --skip-fleet-audit to omit)`);
    }
    summary.fleet = await verifyFleet(fleetScript, args.repo);
  }

  if (args.live) {
    summary.live = await verifyLive({ release, legalUrls });
  }
  return summary;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const args = parseArguments(process.argv.slice(2));
  const summary = {};
  try {
    Object.assign(summary, await verify(args));
    summary.passed = true;
  } catch (error) {
    summary.passed = false;
    summary.error = error.message;
  }
  if (args.json) {
    console.log(JSON.stringify(summary, null, 2));
  } else if (summary.passed) {
    console.log(`PASS Universal Like Button site (v${summary.version}), legal URLs: ${summary.legalUrls.length}`);
    console.log(`Company site: ${summary.publication}`);
    if (summary.fleet && summary.fleet !== "skipped") {
      console.log(`Fleet: ${summary.fleet.ulb}\n       ${summary.fleet["ulb-pro"]}`);
    } else {
      console.log("Fleet: skipped");
    }
    if (summary.live) {
      console.log(`Live: ${summary.live.join(", ")}`);
    }
  } else {
    console.error(summary.error);
  }
  process.exit(summary.passed ? 0 : 1);
}
