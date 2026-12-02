import { execFile } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { after, before } from "node:test";
import { promisify } from "node:util";

const execute = promisify(execFile);
export let emptyBrowserCache;

before(async () => {
  emptyBrowserCache = await mkdtemp(path.join(os.tmpdir(), "like-button-no-browsers-"));
});

after(async () => {
  await rm(emptyBrowserCache, { recursive: true, force: true });
});

export async function runSupportProbe(script, environment) {
  try {
    await execute(process.execPath, ["--input-type=module", "--eval", script], {
      env: { ...process.env, ...environment },
    });
    return { failed: false, message: "" };
  } catch (error) {
    return { failed: true, message: String(error.stderr) };
  }
}
