# Sentiment Analysis — Config

Copy this file to `config.md` in this same directory
(`~/.claude/skills/sentiment-analysis/config.md`) and fill in your value. `config.md`
is machine-local: it lives only in the deployed skill directory and is never committed
to the dotfiles repo.

---

## Vault

- **VAULT_PATH**: `{{PATH_TO_OBSIDIAN_VAULT}}`
  - The vault root that holds `Daily/` and `Reflections/`. Use whatever form this
    machine's tools can open, with no trailing separator. For example:
    - Windows (Claude Desktop): `\\synology01\ian\Obsidian\Personal`
    - WSL with the share mounted: `/mnt/synology01/Obsidian/Personal`
    - macOS with the share mounted: `/Volumes/ian/Obsidian/Personal`
  - Without this file the skill uses `\\synology01\ian\Obsidian\Personal`.
