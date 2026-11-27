// SPDX-License-Identifier: MIT
// The options a script is given on its command line.

import { parseArgs } from "node:util";

/**
 * Reads the options of a command line with `node:util`'s `parseArgs`: prints the usage and
 * ends for `--help` or `-h`, refuses an option it was not told of, an argument that is no
 * option and an option given no value, and names each option in camel case.
 */
export function parseCommandLineOptions(argv, optionSpecs, usageText) {
  const parseOptions = { help: { type: "boolean", short: "h" } };
  for (const [flag, spec] of Object.entries(optionSpecs)) {
    parseOptions[flag] = { type: spec.type, ...(spec.short ? { short: spec.short } : {}) };
  }
  const { values } = parseArgs({
    args: argv,
    options: parseOptions,
    strict: true,
    allowPositionals: false,
  });
  if (values.help) {
    console.log(usageText);
    process.exit(0);
  }
  const result = {};
  for (const [flag, spec] of Object.entries(optionSpecs)) {
    const value = values[flag];
    if (value === undefined) continue;
    if (spec.type === "string" && value.length === 0) {
      throw new Error(`--${flag} requires a value`);
    }
    const targetKey = spec.key ?? flag.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase());
    result[targetKey] = value;
  }
  return result;
}
