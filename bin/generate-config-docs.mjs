#!/usr/bin/env node
// Generate the librarian.toml key tables from the key registry (#1388).
//
//   node bin/generate-config-docs.mjs           rewrite the tables that are stale
//   node bin/generate-config-docs.mjs --check   write nothing; exit 1 if any is stale
//
// The source is plugins/workflow/scripts/librarian-config.keys.tsv, which the loader
// itself reads, so a table cannot promise a key, default or variable that the loader
// does not have. Each table replaces what stands between its two marker lines; the
// rest of the file is hand-written.
//
// Exit codes: 0 up to date (or written), 1 stale under --check, 2 cannot generate.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const REGISTRY = "plugins/workflow/scripts/librarian-config.keys.tsv";
const BEGIN = "<!-- BEGIN GENERATED config keys: edit librarian-config.keys.tsv, then `just gen-config-docs` -->";
const END = "<!-- END GENERATED config keys -->";

const code = (text) => (text === "-" ? "none" : `\`${text}\``);

const TARGETS = [
  {
    path: "plugins/workflow/docs/librarian-config.md",
    header: ["Key", "Type", "File", "Env override", "Default", "Meaning"],
    row: (k) => [code(k.name), k.type, k.scope, code(k.env), code(k.default), k.description],
  },
  {
    path: "plugins/workflow/README.md",
    keys: (all) => all.filter((k) => k.env !== "-"),
    header: ["Variable", "`librarian.toml` key", "Default", "Meaning"],
    row: (k) => [code(k.env), code(k.name), code(k.default), k.description],
  },
];

export function parseRegistry(text) {
  const keys = [];
  for (const line of text.split("\n")) {
    if (line === "" || line.startsWith("#")) continue;
    const fields = line.split("\t");
    if (fields.length !== 6 || fields.includes("")) {
      throw new Error(`${REGISTRY}: malformed row: ${line}`);
    }
    // A pipe would end the table cell.
    if (line.includes("|")) throw new Error(`${REGISTRY}: a row may not contain "|": ${line}`);
    const [name, type, scope, env, dflt, description] = fields;
    keys.push({ name, type, scope, env, default: dflt, description });
  }
  if (keys.length === 0) throw new Error(`${REGISTRY}: no keys`);
  return keys;
}

export function renderTable(target, keys) {
  const line = (cells) => `| ${cells.join(" | ")} |`;
  const shown = target.keys ? target.keys(keys) : keys;
  return [line(target.header), line(target.header.map(() => "---")), ...shown.map((k) => line(target.row(k)))]
    .join("\n");
}

export function replaceRegion(text, table, path) {
  const parts = text.split(`${BEGIN}\n`);
  const tail = parts.length === 2 ? parts[1].split(`${END}\n`) : [];
  if (tail.length !== 2) throw new Error(`${path}: needs exactly one pair of config-key markers`);
  return `${parts[0]}${BEGIN}\n\n${table}\n\n${END}\n${tail[1]}`;
}

function main(argv) {
  const check = argv.length === 1 && argv[0] === "--check";
  if (argv.length > 0 && !check) {
    process.stderr.write("usage: generate-config-docs.mjs [--check]\n");
    return 2;
  }
  let stale = 0;
  try {
    const keys = parseRegistry(readFileSync(join(repoRoot, REGISTRY), "utf8"));
    for (const target of TARGETS) {
      const file = join(repoRoot, target.path);
      const current = readFileSync(file, "utf8");
      const rendered = replaceRegion(current, renderTable(target, keys), target.path);
      if (current === rendered) {
        process.stdout.write(`ok  ${target.path}\n`);
      } else if (check) {
        stale += 1;
        process.stderr.write(
          `generate-config-docs: STALE table in ${target.path}\n`
            + `  Edit ${REGISTRY}, then regenerate: just gen-config-docs\n`,
        );
      } else {
        writeFileSync(file, rendered);
        process.stdout.write(`wrote  ${target.path}\n`);
      }
    }
  } catch (err) {
    process.stderr.write(`generate-config-docs: ${err.message}\n`);
    return 2;
  }
  return stale > 0 ? 1 : 0;
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  process.exit(main(process.argv.slice(2)));
}
