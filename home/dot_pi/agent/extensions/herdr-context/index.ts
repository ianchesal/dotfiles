// herdr-context: when pi runs inside a herdr pane, tell it so. Adds where it is
// (workspace, tab, pane) and ~/.pi/agent/herdr-context.md -- the policy for
// using herdr, shared with Claude Code's SessionStart hook through one chezmoi
// template -- to the system prompt. Outside herdr it registers nothing, so it
// costs nothing anywhere else.
//
// Deployed by chezmoi from Ian's dotfiles (home/dot_pi/agent/extensions/herdr-context);
// edit it there, and the policy in home/.chezmoitemplates/herdr-context.md.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
  const env = process.env;
  if (env.HERDR_ENV !== "1" || !env.HERDR_PANE_ID) return;

  // extensions/herdr-context/index.ts -> the agent dir's herdr-context.md
  const policyPath = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "herdr-context.md");
  let policy = "";
  try {
    policy = readFileSync(policyPath, "utf8").trim();
  } catch {
    policy = "";
  }
  // Built once, so every run sends the same text and the prompt cache holds.
  const context = [
    `herdr session context: workspace ${env.HERDR_WORKSPACE_ID ?? "unknown"}, tab ${env.HERDR_TAB_ID ?? "unknown"}, pane ${env.HERDR_PANE_ID} (this pane).`,
    policy,
  ]
    .filter(Boolean)
    .join("\n\n");

  // A custom section rather than a replaced systemPrompt: pi diffs sections
  // against what the model already has, so an unchanged one costs no cache.
  // The docs call sections "keyed by tag name" without saying Map or object.
  pi.on("before_agent_start", async (event) => {
    const sections = (event.systemPromptOptions as any)?.sections;
    if (sections instanceof Map) {
      sections.set("herdr_context", context);
    } else if (sections && typeof sections === "object") {
      sections.herdr_context = context;
    } else {
      return { systemPrompt: `${event.systemPrompt}\n\n${context}` };
    }
  });
}
