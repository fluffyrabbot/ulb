// Shared helpers for the extension tests: paths, native message framing, a static
// file server, the store on disk and the browser to drive.

import { createHash } from "node:crypto";
import { existsSync, statSync } from "node:fs";
import { cp, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { execFile, spawn } from "node:child_process";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { chromium } from "playwright";

import {
  cachedBrowserExecutable,
  isEveryTestRequired,
  repositoryDirectory,
  startStaticServer,
} from "../TestSupport/index.mjs";
import { HOST_NAME, SAVE_MENUS } from "../BrowserExtension/protocol.js";

const execFileAsync = promisify(execFile);

export { isEveryTestRequired, repositoryDirectory };
export const extensionDirectory = path.join(repositoryDirectory, "BrowserExtension");

/**
 * The native messaging host: on a Mac the application's own executable, elsewhere the
 * `like-button-host` program. `LIKE_BUTTON_HOST_EXECUTABLE` names another build.
 */
function defaultMacHostExecutable() {
  const candidates = [
    path.join(repositoryDirectory, ".build/xcode/Build/Products/Debug/Universal Like Button.app/Contents/MacOS/Universal Like Button"),
    path.join(repositoryDirectory, "build/Build/Products/Debug/Universal Like Button.app/Contents/MacOS/Universal Like Button"),
  ];
  const existing = candidates.filter((candidate) => existsSync(candidate));
  if (existing.length === 0) return candidates[0];
  if (existing.length === 1) return existing[0];
  // Pick the newest built binary so local runs do not silently test a stale build.
  return existing.sort((a, b) => statSync(b).mtimeMs - statSync(a).mtimeMs)[0];
}

export const hostExecutable =
  process.env.LIKE_BUTTON_HOST_EXECUTABLE ??
  (process.platform === "darwin"
    ? defaultMacHostExecutable()
    : path.join(repositoryDirectory, `.build/debug/like-button-host${process.platform === "win32" ? ".exe" : ""}`));

export const hostIsBuilt = existsSync(hostExecutable);
export const notBuiltReason =
  process.platform === "darwin"
    ? "the application is not built; run xcodebuild first"
    : "the host is not built; run swift build --product like-button-host first";

/**
 * Whether every test must run: `LIKE_BUTTON_EVERY_TEST_REQUIRED=1`, which the scripts
 * that verify a machine set. A test left out for want of the host or of a browser is
 * reported as passed over, and a run of such tests ends well; so where every test is
 * required, the want of either is an error and the run fails.
 */
if (isEveryTestRequired && !hostIsBuilt) {
  throw new Error(`Every test is required, and ${notBuiltReason} (${hostExecutable}).`);
}

export async function readManifest() {
  return JSON.parse(await readFile(path.join(extensionDirectory, "manifest.json"), "utf8"));
}

/** The identifier a Chromium browser derives from a manifest's public key. */
export function extensionIdentifier(key) {
  const digest = createHash("sha256").update(Buffer.from(key, "base64")).digest("hex").slice(0, 32);
  return [...digest].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join("");
}

/** One native message: JSON preceded by its length as 32 bits in native byte order. */
export function frame(message) {
  const body = Buffer.from(JSON.stringify(message), "utf8");
  const header = Buffer.alloc(4);
  if (os.endianness() === "LE") header.writeUInt32LE(body.length);
  else header.writeUInt32BE(body.length);
  return Buffer.concat([header, body]);
}

/** Every native message in a buffer; throws if bytes are left over. */
export function unframe(buffer) {
  const messages = [];
  let offset = 0;
  while (offset < buffer.length) {
    const length = os.endianness() === "LE" ? buffer.readUInt32LE(offset) : buffer.readUInt32BE(offset);
    const end = offset + 4 + length;
    if (end > buffer.length) throw new Error("truncated native message");
    messages.push(JSON.parse(buffer.subarray(offset + 4, end).toString("utf8")));
    offset = end;
  }
  return messages;
}

export function temporaryDirectory(name) {
  return mkdtemp(path.join(os.tmpdir(), `like-button-${name}-`));
}

/** The file a run of the host keeps its setting in: beside the store, not where a person's is kept. */
export function hostSettingsFile(storeDirectory) {
  return path.join(storeDirectory, "..", `${path.basename(storeDirectory)}-settings.json`);
}

/** Companion browser-contact heartbeat file written beside `hostSettingsFile(storeDirectory)`. */
export function hostBrowserContactsFile(storeDirectory) {
  return path.join(storeDirectory, "..", `${path.basename(storeDirectory)}-settings-browser-contacts.json`);
}

/** Lock files created beside `hostSettingsFile` and `hostBrowserContactsFile`. */
export async function removeHostStateFiles(storeDirectory) {
  const settings = hostSettingsFile(storeDirectory);
  const contacts = hostBrowserContactsFile(storeDirectory);
  const rates = hostReactionRatesFile(storeDirectory);
  for (const file of [
    settings,
    path.join(path.dirname(settings), `.${path.basename(settings)}.lock`),
    contacts,
    path.join(path.dirname(contacts), `.${path.basename(contacts)}.lock`),
    rates,
    path.join(path.dirname(rates), `.${path.basename(rates)}.lock`),
  ]) {
    await rm(file, { force: true });
  }
}

/** The file a run of the host keeps its counts of reaction rates in, beside the store. */
export function hostReactionRatesFile(storeDirectory) {
  return path.join(storeDirectory, "..", `${path.basename(storeDirectory)}-reaction-rates.json`);
}

/**
 * Runs the host the way a browser does: with the extension's origin as its argument and
 * `input`, framed requests, on standard input. The store, the setting and the counts are
 * those named for `storeDirectory`. Returns the exit status, standard output and the
 * text of standard error.
 */
export async function runHost(storeDirectory, input) {
  const origin = `chrome-extension://${extensionIdentifier((await readManifest()).key)}/`;
  const child = spawn(hostExecutable, [origin], {
    env: {
      ...process.env,
      LIKE_BUTTON_STORE_DIRECTORY: storeDirectory,
      LIKE_BUTTON_SETTINGS_FILE: hostSettingsFile(storeDirectory),
      LIKE_BUTTON_REACTION_RATES_FILE: hostReactionRatesFile(storeDirectory),
      LIKE_BUTTON_ALLOW_LOOPBACK_DOWNLOADS: "1",
    },
  });
  const output = [];
  const errors = [];
  child.stdout.on("data", (chunk) => output.push(chunk));
  child.stderr.on("data", (chunk) => errors.push(chunk));
  child.stdin.end(input);
  const status = await new Promise((resolve) => child.on("close", resolve));
  return { status, output: Buffer.concat(output), errors: Buffer.concat(errors).toString("utf8") };
}

const posixRecordAttributeName = "com.memorysynchub.universal-like-button.record";
const darwinRecordAttributeName = "com.memorysynchub.universal-like-button.record#S";
const reactionRecordFileName = ".reaction.json";

/** The identifier recorded in a reaction's folder, or null when it has none. */
async function reactionIdentifierOf(folder) {
  try {
    return JSON.parse(await readFile(path.join(folder, reactionRecordFileName), "utf8")).id ?? null;
  } catch {
    return null;
  }
}

/** The reactions' folders in a store directory: every folder that is not hidden, with its name. */
async function reactionFolders(storeDirectory) {
  if (!existsSync(storeDirectory)) return [];
  const entries = await readdir(storeDirectory, { withFileTypes: true });
  return entries.filter((entry) => entry.isDirectory() && !entry.name.startsWith(".")).map((entry) => entry.name);
}
const imageExtensions = new Set(["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]);

/**
 * The record the application wrote on a file, or null when it has none. It is read
 * by the platform's own means, not the application's: on Linux the attribute is in the
 * `user` namespace, and on Windows it is a stream of the file, read as `file:name`.
 */
async function readExtendedAttribute(name, file) {
  if (process.platform === "win32") return await readFile(`${file}:${name}`, "utf8");
  const { stdout } =
    process.platform === "darwin"
      ? await execFileAsync("/usr/bin/xattr", ["-p", name, file])
      : await execFileAsync("getfattr", ["--only-values", "--name", `user.${name}`, file]);
  return stdout;
}

/**
 * The record the application wrote on a file, or null when it has none. It is read
 * by the platform's own means: `#S` syncable extended attribute on macOS, `user.`
 * namespace extended attribute on Linux, and NTFS stream on Windows.
 */
async function recordOf(file) {
  const attributeName = process.platform === "darwin" ? darwinRecordAttributeName : posixRecordAttributeName;
  try {
    return JSON.parse(await readExtendedAttribute(attributeName, file));
  } catch {
    return null;
  }
}

/** The address a link file holds: a `.webloc` as Apple platforms write it, or a `.url` as the others do. */
function addressInLinkFile(extension, content) {
  if (extension === "url") return /^URL=(.*)$/m.exec(content)?.[1].trim() ?? "";
  const address = /<key>URL<\/key>\s*<string>([^<]*)<\/string>/.exec(content)?.[1] ?? "";
  return address.replaceAll("&amp;", "&").replaceAll("&lt;", "<").replaceAll("&gt;", ">");
}

/**
 * The items in a store directory, in no particular order, in the shape the application
 * gives them: `id` (the path under the store), `reactionIdentifier`, `payload` as Swift
 * encodes it, `provenance` and `captureDate` in milliseconds. Each item is one file in
 * its reaction's folder.
 */
export async function storedItems(storeDirectory) {
  const items = [];
  for (const folderName of await reactionFolders(storeDirectory)) {
    const folder = path.join(storeDirectory, folderName);
    const reactionIdentifier = await reactionIdentifierOf(folder);
    for (const name of await readdir(folder)) {
      if (name.startsWith(".") || name === "Icon\r") continue;
      const file = path.join(folder, name);
      const extension = path.extname(name).slice(1).toLowerCase();
      let payload;
      if (extension === "webloc" || extension === "url") {
        payload = { link: { _0: addressInLinkFile(extension, await readFile(file, "utf8")) } };
      } else if (extension === "txt") {
        payload = { text: { _0: await readFile(file, "utf8") } };
      } else if (imageExtensions.has(extension)) {
        payload = { image: { fileName: name } };
      } else {
        payload = { file: { fileName: name } };
      }
      const record = await recordOf(file);
      items.push({
        id: `${folderName}/${name}`,
        reactionIdentifier,
        payload,
        provenance: record?.provenance ?? {},
        captureDate: record?.captureDate ?? null,
      });
    }
  }
  return items;
}

/** Polls until the store holds `count` items, then returns them. */
export async function waitForStoredItems(storeDirectory, count, timeout = 15000) {
  const deadline = Date.now() + timeout;
  for (;;) {
    const items = await storedItems(storeDirectory);
    if (items.length >= count) return items;
    if (Date.now() > deadline) throw new Error(`expected ${count} stored items, found ${items.length}`);
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

/** A 1 by 1 PNG. */
export const pngBytes = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
  "base64",
);

/**
 * Serves the extension's files, plus the given extra routes, on a loopback port.
 * A route is a `type` and `body`, or a `respond` function that writes the response
 * itself. Returns the origin and a function that stops the server.
 */
export async function startServer(routes = {}) {
  return startStaticServer({ rootDirectory: extensionDirectory, routes });
}

/**
 * The Chromium build to drive: the one this Playwright version expects, or failing
 * that the newest one already in Playwright's cache, so no download is needed. Null
 * when the cache has none; an error then, where every test is required.
 */
export function chromiumExecutable() {
  const found = cachedBrowserExecutable(chromium);
  if (!found && isEveryTestRequired) {
    throw new Error("Every test is required, and no Chromium build is installed for Playwright.");
  }
  return found;
}

// Preserve the presence and type of the default value independently of the key.
async function nativeHostRegistry(key, operation, state = {}) {
  const { stdout } = await execFileAsync("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", `
    $ErrorActionPreference = 'Stop'
    $path = $env:ULB_TEST_REGISTRY_PATH
    $root = [Microsoft.Win32.Registry]::CurrentUser
    $key = $root.OpenSubKey($path, $true)
    $state = ConvertFrom-Json -InputObject $env:ULB_TEST_REGISTRY_STATE
    try {
      switch ($env:ULB_TEST_REGISTRY_OPERATION) {
        'read' {
          $snapshot = @{ exists = ($null -ne $key); kind = $null; value = $null }
          if ($key -and ($key.GetValueNames() -contains '')) {
            $snapshot.kind = $key.GetValueKind('').ToString()
            if ($snapshot.kind -notin 'String', 'ExpandString') {
              throw 'Unexpected type for the native host registry value'
            }
            $snapshot.value = $key.GetValue('', $null, 'DoNotExpandEnvironmentNames')
          }
          ConvertTo-Json -Compress -InputObject $snapshot
        }
        'write' {
          if ($state.kind) {
            if (!$key) { $key = $root.CreateSubKey($path) }
            $key.SetValue('', [string]$state.value, $state.kind)
          } elseif ($key) {
            $key.DeleteValue('', $false)
            if (!$state.exists -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) {
              $key.Dispose()
              $key = $null
              $root.DeleteSubKey($path, $false)
            }
          }
        }
      }
    } finally {
      if ($key) { $key.Dispose() }
    }
  `], {
    env: {
      ...process.env,
      ULB_TEST_REGISTRY_PATH: key,
      ULB_TEST_REGISTRY_OPERATION: operation,
      ULB_TEST_REGISTRY_STATE: JSON.stringify(state),
    },
  });
  if (operation === "read") return JSON.parse(stdout);
}

/** Calls `probe` until it returns a truthy value, which is returned. */
export async function waitFor(probe, description, timeout = 15000) {
  const deadline = Date.now() + timeout;
  for (;;) {
    const value = await probe();
    if (value) return value;
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${description}`);
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

/**
 * Waits until the capture bar on the page listens for right-clicks. `captureBar.js` adds
 * its listener only once it has read the bar's settings from the extension's storage,
 * which can be after the page has loaded, and a right-click before that opens nothing.
 * The listener is on `window` in the extension's own world, where only the debugger
 * protocol can see it.
 */
export async function waitForCaptureBarListener(page) {
  const session = await page.context().newCDPSession(page);
  try {
    const contexts = new Map();
    session.on("Runtime.executionContextCreated", ({ context }) => contexts.set(context.id, context));
    session.on("Runtime.executionContextDestroyed", ({ executionContextId }) => contexts.delete(executionContextId));
    await session.send("Runtime.enable");
    const { frameTree } = await session.send("Page.getFrameTree");
    const isExtensionWorld = (context) => context.auxData?.frameId === frameTree.frame.id &&
      context.auxData?.type === "isolated" && !context.name.startsWith("__playwright");
    await waitFor(async () => {
      for (const context of [...contexts.values()].filter(isExtensionWorld)) {
        const { result } = await session.send("Runtime.evaluate", { expression: "window", contextId: context.id });
        const { listeners } = await session.send("DOMDebugger.getEventListeners", { objectId: result.objectId });
        if (listeners.some((listener) => listener.type === "contextmenu" && listener.useCapture)) return true;
      }
      return false;
    }, "the capture bar to listen for right-clicks");
  } finally {
    await session.detach();
  }
}

/**
 * Turns on Developer mode in the profile, as it is for anyone who loads an unpacked
 * extension by hand. Without it the browser disables an unpacked extension that reloads.
 */
export async function enableDeveloperMode(context) {
  const page = await context.newPage();
  try {
    await page.goto("chrome://extensions");
    await page.evaluate(() => chrome.developerPrivate.updateProfileConfiguration({ inDeveloperMode: true }));
  } finally {
    await page.close();
  }
}

/**
 * Starts Chromium with a throwaway profile, the unpacked extension, and a temporary
 * store. The application is registered as the native messaging host unless
 * `registerHost` is false; `register` and `unregister` change that while it runs.
 *
 * A dispatched menu click, unlike a real one, does not let the extension read the tab.
 * `hostPermissions` loads a copy of the extension that may read those sites anyway, so
 * a test can follow a click through the page search. `copy` loads a copy without
 * changing it, for a test that edits the extension's files; the directory loaded is
 * returned as `loadedDirectory`.
 *
 * Added to a fresh profile, the extension opens its welcome page, unless it may read
 * every site already. That tab is closed before the test begins, so that the tab a
 * test opens is the active one, unless `keepsWelcome` asks for it as `welcome`.
 */
export async function launchExtension({ registerHost = true, hostPermissions = null, copy = false, keepsWelcome = false } = {}) {
  const manifest = await readManifest();
  const identifier = extensionIdentifier(manifest.key);
  const profileDirectory = await temporaryDirectory("profile");
  const storeDirectory = await temporaryDirectory("store");
  // The host keeps its setting in a file of the test's own, not where a person's is kept.
  const settingsDirectory = await temporaryDirectory("settings");
  const settingsFile = path.join(settingsDirectory, "settings.json");
  // So does it keep its counts of reaction rates.
  const ratesFile = path.join(settingsDirectory, "reaction-rates.json");
  const temporaryDirectories = [profileDirectory, storeDirectory, settingsDirectory];

  let loadedDirectory = extensionDirectory;
  if (hostPermissions || copy) {
    loadedDirectory = await temporaryDirectory("extension");
    temporaryDirectories.push(loadedDirectory);
    await cp(extensionDirectory, loadedDirectory, { recursive: true });
  }
  if (hostPermissions) {
    await writeFile(
      path.join(loadedDirectory, "manifest.json"),
      JSON.stringify({ ...manifest, host_permissions: hostPermissions }),
    );
  }

  // A Chromium started with its own profile directory looks for hosts inside it. On
  // Windows it looks in the registry instead, for a key whose value says where the
  // manifest is. That key is the signed-in person's, not the profile's, so the tests
  // run one file at a time there, and the key is as it was once the browser is closed.
  const hostsDirectory = path.join(profileDirectory, "NativeMessagingHosts");
  const hostManifest = path.join(hostsDirectory, `${HOST_NAME}.json`);
  const registryKey = `Software\\Chromium\\NativeMessagingHosts\\${HOST_NAME}`;
  const usesRegistry = process.platform === "win32";
  let earlierRegistryState;
  let context;
  let closing;
  const close = () => closing ??= (async () => {
    try {
      await context?.close();
    } finally {
      try {
        if (earlierRegistryState) await nativeHostRegistry(registryKey, "write", earlierRegistryState);
      } finally {
        await Promise.all(temporaryDirectories.map((directory) => rm(directory, { recursive: true, force: true })));
      }
    }
  })();
  const register = async () => {
    await mkdir(hostsDirectory, { recursive: true });
    await writeFile(
      hostManifest,
      JSON.stringify({
        name: HOST_NAME,
        description: "Universal Like Button",
        path: hostExecutable,
        type: "stdio",
        allowed_origins: [`chrome-extension://${identifier}/`],
      }),
    );
    if (usesRegistry) await nativeHostRegistry(registryKey, "write", { kind: "String", value: hostManifest });
  };
  const unregister = async () => {
    await rm(hostManifest, { force: true });
    if (usesRegistry) await nativeHostRegistry(registryKey, "write", { exists: earlierRegistryState.exists });
  };
  try {
    if (usesRegistry) earlierRegistryState = await nativeHostRegistry(registryKey, "read");
    if (registerHost) await register();
    else await unregister();

    context = await chromium.launchPersistentContext(profileDirectory, {
      executablePath: chromiumExecutable(),
      headless: true,
      args: [`--disable-extensions-except=${loadedDirectory}`, `--load-extension=${loadedDirectory}`],
      env: {
        ...process.env,
        LIKE_BUTTON_STORE_DIRECTORY: storeDirectory,
        LIKE_BUTTON_SETTINGS_FILE: settingsFile,
        LIKE_BUTTON_REACTION_RATES_FILE: ratesFile,
        LIKE_BUTTON_ALLOW_LOOPBACK_DOWNLOADS: "1",
      },
    });
    const worker = context.serviceWorkers()[0] ?? (await context.waitForEvent("serviceworker", { timeout: 20000 }));

    const welcomeAddress = `chrome-extension://${identifier}/welcome.html`;
    let welcome = null;
    const readsEverySite = ["http://*/*", "https://*/*"].every((origin) => hostPermissions?.includes(origin));
    if (!readsEverySite) {
      await waitFor(() => context.pages().some((page) => page.url() === welcomeAddress), "the welcome page to open");
      welcome = context.pages().find((page) => page.url() === welcomeAddress);
      if (!keepsWelcome) {
        await welcome.close();
        welcome = null;
      }
    }

    /** Which kind of item the context menu holds now. */
    const menuState = () =>
      worker.evaluate(async (menuNames) => {
        const exists = (id) =>
          new Promise((resolve) => chrome.contextMenus.update(id, {}, () => resolve(!chrome.runtime.lastError)));
        const present = await Promise.all(menuNames.map((menuName) => exists(`save:${menuName}:heart`)));
        return { retry: await exists("retry-connection"), reactions: present.every(Boolean), any: present.some(Boolean) };
      }, SAVE_MENUS.map((menu) => menu.name));

    return {
      context, worker, identifier, profileDirectory, storeDirectory, settingsFile, ratesFile, loadedDirectory, register, unregister, menuState, close, welcome,
    };
  } catch (error) {
    try {
      await close();
    } catch (cleanupError) {
      throw new AggregateError([error, cleanupError], "Extension setup and cleanup failed");
    }
    throw error;
  }
}

/**
 * Installs a unified native messaging mock in `worker` wired through both `connectNative`
 * (`hostClient.js`) and `sendNativeMessage`. Tests assign `globalThis.universalLikeButtonTestHostHandler`
 * before (or alongside) calling this helper.
 */
export async function installMockNativeTransport(worker) {
  await worker.evaluate(() => {
    globalThis.universalLikeButtonDisconnectHost?.();
    if (globalThis.universalLikeButtonMockNativeTransportInstalled) return;
    globalThis.universalLikeButtonMockNativeTransportInstalled = true;
    const invoke = (request) => {
      const handler = globalThis.universalLikeButtonTestHostHandler;
      if (!handler) throw new Error("Specified native messaging host not found.");
      return handler(request);
    };
    chrome.runtime.sendNativeMessage = async (_host, request) => invoke(request);
    chrome.runtime.connectNative = () => {
      let disconnected = false;
      const messageListeners = [];
      const disconnectListeners = [];
      const port = {
        error: null,
        onMessage: {
          addListener: (fn) => messageListeners.push(fn),
          removeListener: (fn) => {
            const idx = messageListeners.indexOf(fn);
            if (idx >= 0) messageListeners.splice(idx, 1);
          },
        },
        onDisconnect: {
          addListener: (fn) => disconnectListeners.push(fn),
          removeListener: (fn) => {
            const idx = disconnectListeners.indexOf(fn);
            if (idx >= 0) disconnectListeners.splice(idx, 1);
          },
        },
        postMessage: (request) => {
          if (disconnected) throw new Error("Attempting to use a disconnected port object");
          const requestId = request?.requestId;
          const cleaned = request && typeof request === "object" && "requestId" in request
            ? (() => {
                const copy = { ...request };
                delete copy.requestId;
                return copy;
              })()
            : request;
          Promise.resolve()
            .then(() => invoke(cleaned))
            .then(
              (reply) => {
                if (disconnected) return;
                const correlated =
                  requestId !== undefined && reply && typeof reply === "object" && !Array.isArray(reply)
                    ? { ...reply, requestId }
                    : reply;
                for (const fn of [...messageListeners]) fn(correlated);
              },
              (error) => {
                if (disconnected) return;
                disconnected = true;
                port.error = { message: String(error?.message ?? error) };
                for (const fn of [...disconnectListeners]) fn(port);
              },
            );
        },
        disconnect: () => {
          disconnected = true;
        },
      };
      return port;
    };
  });
}
