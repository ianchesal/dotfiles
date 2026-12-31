import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { pathToFileURL } from "node:url";

const themePath = process.env.PI_THEME_FILE;
const moduleDir = process.env.PI_THEME_MODULE_DIR;
assert.ok(themePath, "usage: pi-theme.test.mjs <theme.json>");
assert.ok(moduleDir, "PI_THEME_MODULE_DIR is required");

const { validateThemeJson } = await import(pathToFileURL(path.join(moduleDir, "theme-schema.js")));
const { loadThemeFromPath, setThemeJsonValidator } = await import(pathToFileURL(path.join(moduleDir, "theme.js")));
setThemeJsonValidator(validateThemeJson);

const source = JSON.parse(readFileSync(themePath, "utf8"));
const scratch = mkdtempSync(path.join(tmpdir(), "pi-theme-test-"));
after(() => rmSync(scratch, { recursive: true, force: true }));

function variant(filename, mutate) {
  const document = structuredClone(source);
  mutate(document);
  const filenamePath = path.join(scratch, filename);
  writeFileSync(filenamePath, JSON.stringify(document));
  return filenamePath;
}

test("source theme loads with pi's real schema and loader", () => {
  const theme = loadThemeFromPath(themePath);
  assert.equal(theme.name, "tokyonight-night");
  assert.equal(theme.appearance, "dark");
});

test("loader rejects missing, additional, and misspelled color roles", () => {
  assert.throws(
    () => loadThemeFromPath(variant("missing.json", (doc) => delete doc.colors.accent)),
    /Missing required color tokens[\s\S]*accent/,
  );
  assert.throws(
    () => loadThemeFromPath(variant("additional.json", (doc) => { doc.colors.extra = "red"; })),
    /Invalid theme/,
  );
  assert.throws(
    () => loadThemeFromPath(variant("misspelled.json", (doc) => {
      doc.colors.accentt = doc.colors.accent;
      delete doc.colors.accent;
    })),
    /Invalid theme/,
  );
});

test("loader rejects missing and circular variable references", () => {
  assert.throws(
    () => loadThemeFromPath(variant("missing-var.json", (doc) => { doc.colors.accent = "absent"; })),
    /Variable reference not found: absent/,
  );
  assert.throws(
    () => loadThemeFromPath(variant("circular-var.json", (doc) => {
      doc.vars.blue = "purple";
      doc.vars.purple = "blue";
    })),
    /Circular variable reference detected/,
  );
});

test("palette stays exact and tool states have distinct backgrounds", () => {
  assert.deepEqual(source.vars, {
    background: "#000000",
    surface: "#1a1b26",
    panel: "#292e42",
    selection: "#283457",
    dark: "#16161e",
    text: "#c0caf5",
    muted: "#a9b1d6",
    dim: "#545c7e",
    border: "#414868",
    blue: "#7aa2f7",
    purple: "#bb9af7",
    cyan: "#7dcfff",
    teal: "#73daca",
    green: "#9ece6a",
    red: "#f7768e",
    yellow: "#e0af68",
    orange: "#ff9e64",
  });
  assert.deepEqual(source.export, {
    pageBg: "background",
    cardBg: "dark",
    infoBg: "selection",
  });
  assert.deepEqual(
    {
      pending: source.colors.toolPendingBg,
      success: source.colors.toolSuccessBg,
      error: source.colors.toolErrorBg,
    },
    { pending: "dark", success: "surface", error: "selection" },
  );
});
