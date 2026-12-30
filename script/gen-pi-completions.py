#!/usr/bin/env python3
"""Generate ~/.config/zsh/completions/_pi from `pi --help`.

Writes straight to the deployed path rather than a chezmoi source file, matching
script/gen-claude-completions.py. The spec is parsed from the locally installed
`pi --help` (and each subcommand's `--help`), which makes it per-machine state.
The destination is already on fpath (home/dot_config/zsh/dot_zshrc) and its dir
carries no `exact_` prefix, so an unmanaged file there survives every apply.

`--if-missing` exits quietly when the spec is already there. That is how
`just pi::update` seeds a fresh machine without reparsing on every run, and it
keeps the destination path known in exactly one place.

Run directly or via: just pi::gen-completions
"""

import os
import pathlib
import re
import shutil
import subprocess
import sys


def resolve_pi_bin():
    """Find the pi executable, honouring PI_BIN for tests."""
    override = os.environ.get("PI_BIN")
    if override:
        return override
    found = shutil.which("pi")
    if found:
        return found
    agent_dir = os.environ.get("PI_CODING_AGENT_DIR") or str(pathlib.Path.home() / ".pi" / "agent")
    launcher = pathlib.Path(agent_dir).expanduser() / "bin" / "pi"
    if launcher.is_file() and os.access(launcher, os.X_OK):
        return str(launcher)
    return "pi"


def capture(*cmd):
    """Run cmd and return (stdout, stderr), or (None, None) if not installed."""
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        return None, None
    return result.stdout, result.stderr


OPTION_LINE_RE = re.compile(
    r"^\s{2}(-[a-zA-Z0-9-]+(?:,\s*-[a-zA-Z0-9-]+)*)"
    r"((?:\s+(?:<[^>]+>|\[[^\]]+\]))*)"
    r"(?:\s+(.+))?$"
)


def parse_option_line(line):
    """Parse an option line into (flags, args, description), or None if not an option."""
    match = OPTION_LINE_RE.match(line)
    if not match:
        return None
    flags = [f.strip() for f in re.split(r",\s*", match.group(1)) if f.strip()]
    args = re.findall(r"<[^>]+>|\[[^\]]+\]", match.group(2) or "")
    desc = (match.group(3) or "").strip()
    return flags, args, desc


def extract_choices(args, description):
    """Extract fixed choice lists from descriptions like `mode: text (default), json, or rpc`."""
    if len(args) != 1:
        return []
    arg_name = args[0].strip("<>[]").lower()
    if arg_name not in ("mode", "level"):
        return []

    candidate = description
    if ":" in candidate:
        candidate = candidate.split(":", 1)[1].strip()
    # Drop trailing parenthetical notes except `(default)`
    candidate = re.sub(r"\s*\(default\)", "", candidate)
    candidate = re.sub(r"\.\s*$", "", candidate)
    # Split on `, or `, ` or `, or `, `
    parts = [p.strip() for p in re.split(r",\s+or\s+|\s+or\s+|,\s*", candidate) if p.strip()]
    if len(parts) >= 2 and all(re.fullmatch(r"[a-z0-9][a-z0-9_-]*", p) for p in parts):
        return parts
    return []


def parse_help(help_text, top_level=True):
    """Parse options and subcommands from `pi --help` or `pi <subcmd> --help`."""
    options, commands = [], []
    section = None
    pending_option = None

    def flush_pending():
        nonlocal pending_option
        if pending_option is not None:
            options.append(pending_option)
            pending_option = None

    for raw in help_text.splitlines():
        line = raw.rstrip("\n")
        stripped = line.strip()

        if not stripped:
            flush_pending()
            continue

        # Section headers start at column 0 and end with ':'
        if not line.startswith(" ") and stripped.endswith(":"):
            flush_pending()
            if stripped == "Commands:":
                section = "commands"
            elif re.match(r"^(?:Options(?:\s+for\s+.+)?|Other options):$", stripped):
                section = "options"
            else:
                section = None
            continue

        if section == "options":
            # Continuation line for the previous option
            if pending_option is not None and re.match(r"^\s{8,}\S", line):
                if pending_option["description"]:
                    pending_option["description"] += " " + stripped
                else:
                    pending_option["description"] = stripped
                continue

            flush_pending()
            parsed = parse_option_line(line)
            if not parsed:
                continue
            flags, args, desc = parsed
            if not flags or flags == ["--"]:
                continue
            pending_option = {"flags": flags, "args": args, "description": desc}

        elif section == "commands":
            if top_level:
                match = re.match(r"^\s{2}pi\s+([a-z][a-z0-9-]*)(?:\s+.*?)?\s{2,}(.+)$", line)
            else:
                match = re.match(r"^\s{2}([a-z][a-z0-9-]*)(?:\s+.*?)?\s{2,}(.+)$", line)
            if not match:
                continue
            commands.append({"name": match.group(1), "description": match.group(2).strip()})

    flush_pending()

    # Deduplicate options by flag tuple (subcommand help can list options across subsections)
    seen = set()
    deduped = []
    for opt in options:
        key = tuple(opt["flags"])
        if key in seen:
            continue
        seen.add(key)
        opt["choices"] = extract_choices(opt["args"], opt["description"])
        deduped.append(opt)

    return deduped, commands


def first_sentence(text):
    """Truncate to the first sentence, to keep descriptions brief."""
    parts = re.split(r"(?<!e\.g\.)(?<!i\.e\.)(?<=\.)\s+", text)
    return parts[0] if parts else ""


def short_desc(text):
    return (
        first_sentence(text)
        .replace("\\", "\\\\")
        .replace("[", "\\[")
        .replace("]", "\\]")
        .replace(":", "\\:")
        .replace("'", "'\\''")
        .strip()
    )


def short_subcmd_desc(text):
    return first_sentence(text).replace("'", "'\\''").replace(":", "\\:").strip()


def arg_action(arg_spec, choices):
    """Build a zsh _arguments action suffix for one option argument."""
    optional = arg_spec.startswith("[")
    name = arg_spec[1:-1].replace(" ", "-")
    lower = name.lower()

    if choices:
        action = "(%s)" % " ".join(choices)
    elif lower == "dir":
        action = "_files -/"
    elif lower in ("file", "path", "output"):
        action = "_files"
    else:
        action = ""

    prefix = "::" if optional else ":"
    return "%s%s:%s" % (prefix, name, action)


def option_spec_lines(options, indent="    "):
    """Render each option as a zsh _arguments spec line."""
    lines = []
    for opt in options:
        flags = opt["flags"]
        args = opt["args"]
        desc = short_desc(opt["description"])
        choices = opt["choices"]
        repeatable = (
            "can be used multiple times" in opt["description"].lower()
            or "(repeatable)" in opt["description"].lower()
        )

        arg_completion = "".join(
            arg_action(a, choices if i == 0 else []) for i, a in enumerate(args)
        )

        shorts = [f for f in flags if re.match(r"^-[^-]", f)]
        longs = [f for f in flags if f.startswith("--")]

        if len(flags) == 2 and shorts and longs:
            short, long = shorts[0], longs[0]
            if repeatable:
                lines.append(
                    "%s'*'{%s,%s}'[%s]%s' \\" % (indent, short, long, desc, arg_completion)
                )
            else:
                lines.append(
                    "%s'(%s %s)'{%s,%s}'[%s]%s' \\"
                    % (indent, short, long, short, long, desc, arg_completion)
                )
        else:
            star = "*" if repeatable else ""
            for flag in flags:
                lines.append("%s'%s%s[%s]%s' \\" % (indent, star, flag, desc, arg_completion))
    return lines


def render_subcommand_fn(name, options, subcommands):
    """Render a `_pi_<name>()` helper for one pi subcommand."""
    fn_name = "_pi_%s" % name.replace("-", "_")
    spec_lines = "\n".join(option_spec_lines(options))

    if subcommands:
        subcmd_lines = "\n".join(
            "      '%s:%s'" % (c["name"], short_subcmd_desc(c["description"]))
            for c in subcommands
        )
        return f"""{fn_name}() {{
  local context state state_descr line
  typeset -A opt_args

  _arguments -C \\
{spec_lines}
    '1:subcommand:->subcmd' \\
    '*:argument:_files' && return 0

  case $state in
    subcmd)
      local -a subcommands
      subcommands=(
{subcmd_lines}
      )
      _describe '{name} subcommand' subcommands
      ;;
  esac
}}"""

    if name == "update":
        pos_line = "    '*:target:(self pi)'"
    else:
        pos_line = "    '*:argument:_files'"

    return f"""{fn_name}() {{
  _arguments \\
{spec_lines}
{pos_line}
}}"""


def render(version, options, commands, subcmd_details):
    spec_lines = "\n".join(option_spec_lines(options))
    subcmd_lines = "\n".join(
        "      '%s:%s'" % (c["name"], short_subcmd_desc(c["description"])) for c in commands
    )
    subcmd_fns = "\n\n".join(
        render_subcommand_fn(c["name"], *subcmd_details[c["name"]])
        for c in commands
        if c["name"] in subcmd_details
    )
    dispatch_cases = "\n".join(
        "        %s) _pi_%s ;;" % (c["name"], c["name"].replace("-", "_"))
        for c in commands
        if c["name"] in subcmd_details
    )

    return f"""#compdef pi
# Generated by script/gen-pi-completions.py from pi {version}
# Do not edit by hand — regenerate with: just pi::gen-completions

{subcmd_fns}

_pi() {{
  local context state state_descr line
  typeset -A opt_args

  _arguments -C \\
{spec_lines}
    '1:command:->cmd' \\
    '*::arg:->args' && return 0

  case $state in
    cmd)
      local -a commands
      commands=(
{subcmd_lines}
      )
      _describe 'command' commands
      ;;
    args)
      case $line[1] in
{dispatch_cases}
        *) _files ;;
      esac
      ;;
  esac
}}

_pi "$@"
"""


def completion_dest():
    """The live completions dir on fpath -- deliberately not a chezmoi source path."""
    zdotdir = os.environ.get("ZDOTDIR") or str(pathlib.Path.home() / ".config" / "zsh")
    return pathlib.Path(zdotdir).expanduser() / "completions" / "_pi"


def main():
    args = sys.argv[1:]
    if_missing = "--if-missing" in args
    if [a for a in args if a != "--if-missing"]:
        print(f"usage: {pathlib.Path(sys.argv[0]).name} [--if-missing]", file=sys.stderr)
        return 2

    dest = completion_dest()
    if if_missing and dest.exists():
        return 0

    pi_bin = resolve_pi_bin()
    help_out, help_err = capture(pi_bin, "--help")
    if help_out is None:
        print("pi is not installed; nothing to generate", file=sys.stderr)
        return 1
    help_text = help_out + help_err
    version_out, _ = capture(pi_bin, "--version")
    version = (version_out or "").strip()

    options, commands = parse_help(help_text, top_level=True)
    if not options and not commands:
        print("pi --help produced nothing to parse; refusing to write", file=sys.stderr)
        return 1

    subcmd_details = {}
    for cmd in commands:
        sub_out, sub_err = capture(pi_bin, cmd["name"], "--help")
        if sub_out is None:
            continue
        sub_opts, sub_cmds = parse_help(sub_out + sub_err, top_level=False)
        if sub_opts or sub_cmds:
            subcmd_details[cmd["name"]] = (sub_opts, sub_cmds)

    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(render(version, options, commands, subcmd_details))
    print(f"Wrote {dest} ({version})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
