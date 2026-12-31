#!/bin/bash
# builds the Pi package from this tree, generated each time and never committed.
#   build-pi.sh <out-dir>                 the package tree: package.json, skills/, agents/ (pi-subagents
#                                         seats), references and the root docs. never hooks
#   build-pi.sh --root <path> <out-dir>   resolve <plugin-root> directly to <path> instead of leaving it symbolic
#   build-pi.sh --check <dir>             scan a built tree: manifest, skill names, seats (roster models, Pi
#                                         tool names), leftover Claude Code names, plugin-root paths
#   build-pi.sh --live-check <dir>        load a built tree in the Pi CLI (PI_BIN, else `pi` on PATH) with a
#                                         throwaway agent dir and read back its skills over RPC
#   build-pi.sh --verify                  build into temp dirs with a symbolic and a resolved root, check both
#                                         (and run --live-check when Pi is found), remove them
#   build-pi.sh --help                    this text, on stdout
# exit: 0 done · 1 failed: a broken source tree, an output path it won't replace, --check or
# --live-check problems, a missing or old python3 · 64 bad flags or arguments.
# needs bash and python3 3.11+. the same input builds the same bytes. a build goes into a temp sibling
# and moves into place whole, so a failed run leaves the previous tree as it was and a rerun replaces
# the tree it made and nothing else. the seat-to-model map is pi/models.json, explained in pi/MODELS.md;
# every other mapping is in pi/PORTING.md. installing is scripts/install-pi.sh.
set -u
unset CDPATH                          # an exported CDPATH makes cd print, and $(cd …) capture it
repo=$(cd "$(dirname "$0")/.." && pwd)
python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null || {
  echo "build-pi: needs python3 3.11 or newer; found: $(python3 --version 2>&1 || echo none)" >&2
  exit 1
}
KRU_REPO=$repo exec python3 -I - "$@" <<'PY'
import itertools, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

REPO = Path(os.environ["KRU_REPO"])
MARKER = ".kru-pi-build"             # a tree this script made; the only kind it replaces
PACKAGE = "kru"                      # pi-subagents package id: seats register as kru.<seat>
ROOT_TOKEN = "<plugin-root>"         # stands for the package directory until an install knows it

def die(msg):
    print(f"build-pi: {msg}", file=sys.stderr)
    sys.exit(1)

# ---------------------------------------------------------------------------------------------
# the model map: pi/models.json. every seat names one roster model; prose that names a Claude
# family gets the roster model of that tier. checked here so a seat added upstream with no row
# fails the build instead of shipping on the session's default model
# ---------------------------------------------------------------------------------------------
PROVIDER = ROSTER = SEAT_MODELS = PROSE_MODELS = None   # set by load_models() once the arguments parse

def load_models():
    global PROVIDER, ROSTER, SEAT_MODELS, PROSE_MODELS
    try:
        m = json.loads((REPO / "pi/models.json").read_text(encoding="utf-8"))
        PROVIDER, ROSTER, SEAT_MODELS, PROSE_MODELS = m["provider"], m["roster"], m["seats"], m["prose"]
    except KeyError as e:
        die(f"pi/models.json: no {e.args[0]!r} key")
    except (OSError, ValueError, TypeError) as e:
        die(f"pi/models.json: {e}")
    if not (isinstance(PROVIDER, str) and isinstance(ROSTER, list)
            and isinstance(SEAT_MODELS, dict) and isinstance(PROSE_MODELS, dict)
            and all(isinstance(x, str) for x in [*ROSTER, *SEAT_MODELS.values(), *PROSE_MODELS.values()])):
        die("pi/models.json: provider must be a string, roster a list of model ids, seats and prose "
            "objects whose values are model ids")

def check_model_map():
    seats = sorted(p.stem for p in (REPO / "agents").glob("*.md"))
    if len(set(ROSTER)) != len(ROSTER):
        die("pi/models.json: roster lists a model twice")
    missing = [s for s in seats if s not in SEAT_MODELS]
    extra = [s for s in SEAT_MODELS if s not in seats]
    if missing or extra:
        die(f"pi/models.json: seats without a model {missing}, rows without a seat {extra}")
    for where, table in (("seats", SEAT_MODELS), ("prose", PROSE_MODELS)):
        bad = {k: v for k, v in table.items() if v not in ROSTER}
        if bad:
            die(f"pi/models.json: {where} name models outside the roster: {bad}")
    if set(PROSE_MODELS) != {"opus", "sonnet", "haiku", "fable"}:
        die("pi/models.json: prose needs exactly opus, sonnet, haiku and fable")

# Pi's built-in tools. a seat's tools line is a strict allowlist, so it names only these
PI_TOOLS = {"read", "bash", "edit", "write", "grep", "find", "ls"}
# a seat with no tools line (a builder) gets every built-in tool
BUILDER_TOOLS = ["read", "bash", "edit", "write", "grep", "find", "ls"]
MCP_TOOL = re.compile(r"mcp__[A-Za-z0-9_-]+__[A-Za-z0-9_-]+")
# a seat's Claude Code tools line, name by name. None drops it: Pi has no such built-in (see
# pi/PORTING.md). a name that maps to nothing stops the build
SEAT_TOOLS = {
    "Read": ["read"], "Grep": ["grep"], "Glob": ["find"], "Bash": ["bash"],
    "Edit": ["edit"], "MultiEdit": ["edit"], "NotebookEdit": ["edit"], "Write": ["write"],
    "Skill": ["read"], "WebFetch": ["bash"], "WebSearch": None, "TodoWrite": None,
    "ToolSearch": None, "AskUserQuestion": None,
}
# a seat's effort pin becomes its pi-subagents thinking level; no pin inherits the session's
THINKING = {"low": "low", "medium": "medium", "high": "high", "xhigh": "xhigh", "max": "xhigh"}

# a backticked tool name, as the model sees it in a skill or seat prompt
TOOL_NAMES = {
    "Agent": "`subagent`",
    "Bash": "`bash`",
    "Edit": "`edit`",
    "MultiEdit": "`edit`",
    "NotebookEdit": "`edit`",
    "Write": "`write`",
    "Read": "`read`",
    "Grep": "`grep`",
    "Glob": "`find`",
    "WebFetch": "`bash` (`curl`)",
    "WebSearch": "a web search",
    "Skill": "`read`",
    "ToolSearch": "`tool_search`",
    "AskUserQuestion": "a question in your reply",
    "SendMessage": "`subagent` `resume`",
    "TaskCreate": "a todo file",
    "TaskUpdate": "a todo file",
    "TaskList": "a todo file",
    "TaskGet": "a todo file",
    "TodoWrite": "a todo file",
    "TaskOutput": "`bg_wait`",
    "TaskStop": "`subagent` `interrupt`",
    # pi-subagents ships `scout` for codebase recon; planning is a general subagent's or kru.planner's
    "Explore": "the `scout` subagent",
    "Plan": "a planning subagent",
}
# --check fails when one of these is left behind, backticked, in a document the model reads
CLAUDE_ONLY = set(TOOL_NAMES) | {"Task"}
# skills about other platforms use these words as their own vocabulary (Cloudflare's `Agent` and
# `Workflow` classes, Go's `Read`, the tool names in a Sky run's `approvalPolicy`), and update,
# eval-review and sky document Claude Code itself (its tools and its /kru: commands), so the
# tool-name and slash-command rules skip them
OWN_VOCABULARY = ("skills/workers-best-practices/", "skills/agents-sdk/", "skills/cloudflare/",
                  "skills/durable-objects/", "skills/nextjs-on-cloudflare/", "skills/update/",
                  "skills/sky/", "skills/go/", "skills/eval-review/")
# skills that write or record the upstream seat files, whose `model:` lines are Claude ids that
# pi/models.json maps at build time. their model names are the rule they teach, so they stay
MODEL_VOCABULARY = ("skills/roster/", "skills/update/", "skills/writing-for-agents/")
# Pi runs a skill as /skill:<name>, and kru's skills are named kru:<name>
SLASH_SKILL = (re.compile(r"(?<![\w/.:$-])/kru:([a-z][a-z0-9-]*)"), r"/skill:kru:\1")
DOUBLE_ARTICLE = re.compile(r"\b(No|no|own|the|The|your|a|an) (?:the|an?) (`scout` subagent|planning subagent)")
# targeted Pi rewords. every pair must match in its source file or the build stops, so an upstream
# edit that moves a passage is caught during sync instead of shipping Claude wording
REWORDS = {
    "skills/setup/SKILL.md": [
        ("**The lead's board is user-scoped too.** The task tools it tracks work in ship off on newer models,\n"
         "and their one switch is `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` in `~/.claude/settings.json` → `env`. Check\n"
         "`env`; unset, hand the user the line `${CLAUDE_PLUGIN_ROOT}/hooks/check-task-tools.sh` prints — it\n"
         "lands on their next restart.",
         "**The lead's board is a todo file.** Pi has no task tools, so there is nothing to switch on: the\n"
         "lead keeps its worklist in a todo file it owns."),
    ],
    "skills/lead/SKILL.md": [
        ("Keep a running worklist in the task tools (`TaskCreate` ·\n`TaskUpdate`, or `TodoWrite` where those are off).",
         "Keep a running worklist in a todo file you own (Pi has no task\ntools)."),
    ],
}
REWORDS_USED = set()

CLAUDE_MODEL_ID = re.compile(r"claude-(opus|sonnet|haiku|fable)-[0-9](?:[0-9.-]*[0-9])?")
CLAUDE_MODEL_NAME = re.compile(r"\b(?:Claude )?(Opus|Sonnet|Haiku|Fable)(?: [0-9]+(?:\.[0-9]+)*)?\b")
CLAUDE_MODEL_ALIAS = re.compile(r"`(opus|sonnet|haiku|fable)`")
CLAUDE_MODEL_LEFT = re.compile(r"claude-(?:opus|sonnet|haiku|fable)|\b(?:Opus|Sonnet|Haiku|Fable)\b"
                               r"|`(?:opus|sonnet|haiku|fable)`")
ROOT_NOTE = ("`<plugin-root>` below is the kru package directory: the one that holds `skills/`, "
             "`agents/` and `references/`.\n\n")
EXPLICIT_ROOT = None                  # --root <path>: resolve <plugin-root> to <path> directly

# skill frontmatter Pi reads (besides name and description); allowed-tools names Claude Code tools
# and user-invocable has no Pi meaning, so both are dropped
SKILL_KEYS = ("disable-model-invocation", "license", "metadata", "compatibility")
# seat frontmatter the build knows. any other key stops it: a key such as disallowedTools narrows a
# seat in Claude Code, and dropping it silently would ship that seat with more tools than upstream gave it
SEAT_KEYS = {"name", "description", "model", "tools", "effort", "memory", "experimental"}
ROOT_DOCS = ["ROSTER.md", "SOURCES.md", "TRACKER.md", "PREFERENCES.md"]
COPY_DIRS = ["references", "scripts/asset"]
RUNTIME_SCRIPTS = ["scripts/kru-store.sh", "scripts/kru-merge-lines.sh"]
LEGAL = ["LICENSE", "NOTICE", "VERSION"]
MAX_DESCRIPTION = 1024                # Pi's skill description limit

# ---------------------------------------------------------------------------------------------

def split_fm(text, where):
    if not text.startswith("---\n"):
        die(f"{where}: no frontmatter")
    end = text.find("\n---\n", 4)
    if end < 0:
        die(f"{where}: frontmatter not closed")
    return text[4:end], text[end + 5:]

def parse_fm(fm, where):
    """top-level keys of a frontmatter block, as strings; block scalars and wrapped values joined."""
    out, key, val = {}, None, []
    def flush():
        if key is not None:
            first, rest = val[0], [v.strip() for v in val[1:] if v.strip()]
            if first in (">", "|", ">-", "|-", ">+", "|+"):
                out[key] = " ".join(rest)
            else:
                s = " ".join([first] + rest).strip()
                if len(s) >= 2 and s[0] == s[-1] and s[0] in "'\"":
                    try:
                        s = json.loads(s, strict=False) if s[0] == '"' else s[1:-1].replace("''", "'")
                    except ValueError as e:
                        die(f"{where}: {key}: a double-quoted value this build cannot read ({e})")
                out[key] = s
    for line in fm.split("\n"):
        m = re.match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line)
        if m:
            flush(); key, val = m.group(1), [m.group(2).strip()]
        elif key is not None:
            val.append(line)
    flush()
    return out

def keep_keys(fm, keys):
    """the lines of a frontmatter block under the given top-level keys, nested lines included."""
    out, keep = [], False
    for line in fm.split("\n"):
        m = re.match(r"^([A-Za-z0-9_-]+):", line)
        if m:
            keep = m.group(1) in keys
        if keep:
            out.append(line)
    return "\n".join(out)

def one_line(s):
    return " ".join(s.split())

def rewrite_root(text, root):
    return text.replace("${CLAUDE_PLUGIN_ROOT}", root).replace("$CLAUDE_PLUGIN_ROOT", root)

def gateway(model):
    return f"{PROVIDER}/{model}"

# ROSTER.md's model section pins seats to Claude ids. the build swaps it, from its heading through
# the closing "Fable 5.2 is the premium tier" paragraph, for the roster model each seat runs on. both
# anchors must be found, once each, in order and with no heading between them, or the build stops
ROSTER_MODEL_START = "## Model tiers\n"
ROSTER_MODEL_END = "Fable 5.2 is the premium tier"

def roster_model_section():
    tiers = {}
    for seat in sorted(SEAT_MODELS):
        tiers.setdefault(SEAT_MODELS[seat], []).append(seat)
    rows = "".join(f"| {', '.join(f'`{s}`' for s in seats)} | **`{gateway(model)}`** |\n"
                   for model, seats in sorted(tiers.items()))
    unused = [m for m in ROSTER if m not in tiers]
    spare = (f" The roster's other models (`{'`, `'.join(unused)}`) carry no seat.") if unused else ""
    return (ROSTER_MODEL_START + "\nEvery seat is a pi-subagents agent (`kru.<seat>`) pinned to a "
            f"`{PROVIDER}` model in its `model:` line, so the team's cost does not follow the session's "
            "model. `pi/MODELS.md` in the kru-pi repo says why each seat runs where it does." + spare + "\n\n"
            "| Seat(s) | `model:` |\n|---|---|\n" + rows + "\n"
            "**Thinking is pinned where the output *is* a judgment, and inherited everywhere else.** A seat's "
            "`thinking:` line keeps its upstream effort pin (`high` on the review and planning seats, `medium` "
            "on the mechanical ones); every other seat moves with the session.\n")

def roster_models(text):
    starts = [m.start() for m in re.finditer(r"(?m)^" + re.escape(ROSTER_MODEL_START), text)]
    ends = [m.start() for m in re.finditer(r"(?m)^" + re.escape(ROSTER_MODEL_END), text)]
    if len(starts) != 1 or len(ends) != 1 or ends[0] < starts[0]:
        die(f"ROSTER.md: the model section needs one {ROSTER_MODEL_START.strip()!r} heading followed by one "
            f"paragraph starting {ROSTER_MODEL_END!r} (found {len(starts)} and {len(ends)}); "
            "update ROSTER_MODEL_START / ROSTER_MODEL_END in scripts/build-pi.sh to match ROSTER.md")
    blank = re.compile(r"\n[ \t]*\n").search(text, ends[0])
    start, end = starts[0], (blank.start() + 1 if blank else len(text))
    if re.search(r"(?m)^#{1,6} ", text[start + len(ROSTER_MODEL_START):ends[0]]):
        die(f"ROSTER.md: a heading sits between {ROSTER_MODEL_START.strip()!r} and the paragraph starting "
            f"{ROSTER_MODEL_END!r}; update ROSTER_MODEL_START / ROSTER_MODEL_END in scripts/build-pi.sh")
    return text[:start] + roster_model_section() + text[end:]

DOC_TRANSFORMS = {"ROSTER.md": roster_models}

def rewrite_models(text):
    text = CLAUDE_MODEL_ID.sub(lambda m: gateway(PROSE_MODELS[m.group(1)]), text)
    text = CLAUDE_MODEL_ALIAS.sub(lambda m: f"`{gateway(PROSE_MODELS[m.group(1)])}`", text)
    return CLAUDE_MODEL_NAME.sub(lambda m: gateway(PROSE_MODELS[m.group(1).lower()]), text)

def rewrite(text, root, rel):
    """every rule, for a markdown file the model reads."""
    for old, new in REWORDS.get(rel, []):
        if old in text:
            text = text.replace(old, new)
            REWORDS_USED.add((rel, old))
    text = rewrite_root(text, root)
    if not rel.startswith(MODEL_VOCABULARY):
        text = rewrite_models(text)
    if rel.startswith(OWN_VOCABULARY):
        return text
    text = SLASH_SKILL[0].sub(SLASH_SKILL[1], text)
    text = re.sub(r"`(" + "|".join(TOOL_NAMES) + r")`", lambda m: TOOL_NAMES[m.group(1)], text)
    return DOUBLE_ARTICLE.sub(lambda m: f"{m.group(1)} {m.group(2)}", text)

def is_text(path):
    try:
        path.read_text(encoding="utf-8"); return True
    except (UnicodeDecodeError, OSError):
        return False

def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")

def tracked(f):
    return not {"node_modules", ".DS_Store"} & set(f.parts)

def with_note(text, root):
    if root != ROOT_TOKEN or ROOT_TOKEN not in text:
        return text
    if text.startswith("---\n"):
        end = text.find("\n---\n", 4)
        if end >= 0:
            cut = end + 5
            return text[:cut] + "\n" + ROOT_NOTE.rstrip("\n") + "\n" + text[cut:]
    return ROOT_NOTE + text

def copy_file(src, dst, root, rel):
    dst.parent.mkdir(parents=True, exist_ok=True)
    if is_text(src):
        text = src.read_text(encoding="utf-8")
        if rel in DOC_TRANSFORMS:
            text = DOC_TRANSFORMS[rel](text)
        text = with_note(rewrite(text, root, rel), root) if src.suffix == ".md" else rewrite_root(text, root)
        write(dst, text)
        shutil.copymode(src, dst)
    else:
        shutil.copy2(src, dst)

# ---- skills -----------------------------------------------------------------------------------

def build_skills(out, root):
    count = 0
    for sdir in sorted(p for p in (REPO / "skills").iterdir() if p.is_dir()):
        skill = sdir / "SKILL.md"
        if not skill.is_file():
            die(f"{sdir.relative_to(REPO)}: no SKILL.md")
        for f in sorted(sdir.rglob("*")):
            if f.is_file() and tracked(f) and f != skill:
                rel = f.relative_to(REPO).as_posix()
                copy_file(f, out / rel, root, rel)
        rel = skill.relative_to(REPO).as_posix()
        fm_text, body = split_fm(skill.read_text(encoding="utf-8"), rel)
        fm = parse_fm(fm_text, rel)
        if fm.get("name") != sdir.name:
            die(f"{rel}: frontmatter name {fm.get('name')!r} differs from the folder name")
        if not fm.get("description"):
            die(f"{rel}: no description")
        desc = one_line(fm["description"])
        if not rel.startswith(MODEL_VOCABULARY):
            desc = rewrite_models(desc)
        if not rel.startswith(OWN_VOCABULARY):
            desc = SLASH_SKILL[0].sub(SLASH_SKILL[1], desc)
        if len(desc) > MAX_DESCRIPTION:
            die(f"{rel}: description is {len(desc)} characters; Pi drops a skill over {MAX_DESCRIPTION}")
        rest = keep_keys(fm_text, SKILL_KEYS)
        # the kru: prefix keeps the names every other harness uses, which name-based skill filters match on
        head = f"---\nname: kru:{sdir.name}\ndescription: {json.dumps(desc, ensure_ascii=False)}\n"
        head += (rest + "\n" if rest else "") + "---\n"
        write(out / rel, with_note(head + rewrite(body, root, rel), root))
        count += 1
    return count

# ---- seats ------------------------------------------------------------------------------------

def seat_tools(value, where):
    if not value.strip():
        return list(BUILDER_TOOLS)
    tools = []
    for name in (t.strip() for t in value.split(",")):
        if not name:
            continue
        if MCP_TOOL.fullmatch(name):
            continue                  # no MCP server is wired for seats; pi/PORTING.md says what that costs
        if name not in SEAT_TOOLS:
            die(f"{where}: tool {name!r} has no Pi mapping; add it to SEAT_TOOLS")
        for t in SEAT_TOOLS[name] or []:
            if t not in tools:
                tools.append(t)
    if "edit" in tools or "write" in tools:
        die(f"{where}: a tools line that edits should be omitted (builders get every Pi tool)")
    for t in ("ls",):                 # a read-only seat lists directories with ls, not Glob
        if t not in tools:
            tools.append(t)
    return tools

def build_seats(out, root):
    count = 0
    for f in sorted((REPO / "agents").glob("*.md")):
        rel = f.relative_to(REPO).as_posix()
        fm_text, body = split_fm(f.read_text(encoding="utf-8"), rel)
        fm = parse_fm(fm_text, rel)
        unknown = sorted(set(fm) - SEAT_KEYS)
        if unknown:
            die(f"{rel}: frontmatter {unknown} has no Pi mapping; add it to SEAT_KEYS and build_seats")
        name = fm.get("name", "")
        if name != f.stem:
            die(f"{rel}: frontmatter name {name!r} differs from the file name")
        if not fm.get("description"):
            die(f"{rel}: no description")
        lines = [f"name: {name}", f"package: {PACKAGE}",
                 f"description: {json.dumps(rewrite_models(one_line(fm['description'])), ensure_ascii=False)}",
                 f"model: {gateway(SEAT_MODELS[name])}"]
        effort = fm.get("effort", "").strip()
        if effort:
            if effort not in THINKING:
                die(f"{rel}: effort {effort!r} has no Pi thinking level")
            lines.append(f"thinking: {THINKING[effort]}")
        lines.append(f"tools: {', '.join(seat_tools(fm.get('tools', ''), rel))}")
        # the seat body replaces Pi's base prompt; the repo's AGENTS.md and the kru skills stay visible
        lines += ["systemPromptMode: replace", "inheritProjectContext: true", "inheritSkills: true"]
        text = "---\n" + "\n".join(lines) + "\n---\n" + rewrite(body, root, rel)
        write(out / rel, with_note(text, root))
        count += 1
    return count

# ---- the tree ---------------------------------------------------------------------------------

def version():
    return (REPO / "VERSION").read_text(encoding="utf-8").strip()

def manifest():
    return {
        "name": "kru-pi",
        "version": version(),
        "private": True,
        "description": "kru for Pi: kru's skills, and its seats as pi-subagents agents (kru.<seat>).",
        "license": "SEE LICENSE IN LICENSE",
        "keywords": ["pi-package"],
        "pi": {"skills": ["./skills"]},
        "pi-subagents": {"agents": ["./agents"]},
    }

def build_tree(out, root):
    check_model_map()
    write(out / "package.json", json.dumps(manifest(), indent=2) + "\n")
    skills = build_skills(out, root)
    seats = build_seats(out, root)
    for rel in ROOT_DOCS:
        copy_file(REPO / rel, out / rel, root, rel)
    for d in COPY_DIRS:
        for f in sorted((REPO / d).rglob("*")):
            if f.is_file() and tracked(f):
                rel = f.relative_to(REPO).as_posix()
                copy_file(f, out / rel, root, rel)
    for rel in RUNTIME_SCRIPTS + LEGAL:
        copy_file(REPO / rel, out / rel, root, rel)
    missed = [(rel, old[:60]) for rel, pairs in REWORDS.items() for old, _ in pairs
              if (rel, old) not in REWORDS_USED]
    if missed:
        die(f"rewords that matched nothing (update REWORDS in scripts/build-pi.sh): {missed}")
    write(out / MARKER, json.dumps({"version": version(), "root": root}) + "\n")
    return skills, seats

def claim(out):
    """refuse to replace a directory this script did not make."""
    try:
        ours = out.is_dir() and ((out / MARKER).is_file() or not any(out.iterdir()))
    except OSError as e:
        die(f"{out}: {e}")
    if out.exists() and not ours:
        die(f"{out}: exists and is not a kru-pi build; remove it or pick another path")

def build(out, root):
    out = out.resolve()
    claim(out)
    try:
        out.parent.mkdir(parents=True, exist_ok=True)
        tmp = Path(tempfile.mkdtemp(prefix=f".{out.name}.", dir=out.parent))
    except OSError as e:
        die(f"{out}: {e}")
    try:
        umask = os.umask(0); os.umask(umask)
        os.chmod(tmp, 0o777 & ~umask)     # mkdtemp makes 0700; a shared install needs the usual mode
        skills, seats = build_tree(tmp, root)
        old = None
        if out.exists():
            old = Path(tempfile.mkdtemp(prefix=f".{out.name}.old.", dir=out.parent))
            try:
                out.rename(old / "tree")
            except BaseException:
                old.rmdir()
                raise
        try:
            tmp.rename(out)
        except BaseException:
            if old:
                (old / "tree").rename(out)
                shutil.rmtree(old)
            raise
        if old:
            shutil.rmtree(old, ignore_errors=True)
            if old.exists():
                print(f"build-pi: built, but could not remove the previous tree at {old}", file=sys.stderr)
    except BaseException as e:
        shutil.rmtree(tmp, ignore_errors=True)
        if isinstance(e, OSError):
            die(f"{out}: {e}")
        raise
    print(f"built kru-pi {version()} at {out}: {skills} skills, {seats} seats, no hooks")

# ---- checks -----------------------------------------------------------------------------------

def check(out):
    out = Path(out)
    bad = []
    def fail(msg): bad.append(msg)
    try:
        m = json.loads((out / "package.json").read_text(encoding="utf-8"))
    except Exception as e:
        die(f"{out}/package.json: {e}")
    if m.get("pi", {}).get("skills") != ["./skills"] or m.get("pi-subagents", {}).get("agents") != ["./agents"]:
        fail("package.json: pi.skills or pi-subagents.agents is not the built layout")
    if "pi-package" not in m.get("keywords", []):
        fail("package.json: no pi-package keyword")
    if (out / "hooks").exists() or (out / "extensions").exists() or m.get("pi", {}).get("extensions"):
        fail("the package carries hooks or extensions; kru-pi is hooks-free")
    src_skills = sorted(p.name for p in (REPO / "skills").iterdir() if (p / "SKILL.md").is_file())
    got = sorted(p.parent.name for p in (out / "skills").glob("*/SKILL.md"))
    if got != src_skills:
        fail(f"skills: built {len(got)}, source has {len(src_skills)}")
    for sk in (out / "skills").glob("*/SKILL.md"):
        fm = parse_fm(split_fm(sk.read_text(encoding="utf-8"), str(sk))[0], str(sk))
        if fm.get("name") != f"kru:{sk.parent.name}":
            fail(f"{sk.relative_to(out)}: name {fm.get('name')!r}, want kru:{sk.parent.name}")
        if not fm.get("description") or len(fm["description"]) > MAX_DESCRIPTION:
            fail(f"{sk.relative_to(out)}: description missing or over {MAX_DESCRIPTION}")
        if "allowed-tools" in fm or "user-invocable" in fm:
            fail(f"{sk.relative_to(out)}: Claude Code-only frontmatter left")
    src_seats = sorted(p.stem for p in (REPO / "agents").glob("*.md"))
    seats = sorted((out / "agents").glob("*.md"))
    if [p.stem for p in seats] != src_seats:
        fail(f"seats: built {len(seats)}, source has {len(src_seats)}")
    roster = {gateway(x) for x in ROSTER}
    for s in seats:
        fm = parse_fm(split_fm(s.read_text(encoding="utf-8"), str(s))[0], str(s))
        where = s.relative_to(out)
        if fm.get("package") != PACKAGE or fm.get("name") != s.stem:
            fail(f"{where}: not registered as {PACKAGE}.{s.stem}")
        if fm.get("model") not in roster:
            fail(f"{where}: model {fm.get('model')!r} is not a roster model")
        if fm.get("thinking") and fm["thinking"] not in THINKING.values():
            fail(f"{where}: thinking {fm['thinking']!r} is not a Pi level")
        tools = [t.strip() for t in fm.get("tools", "").split(",") if t.strip()]
        if not tools or set(tools) - PI_TOOLS:
            fail(f"{where}: tools {tools} must be Pi built-ins only")
        for k in ("memory", "experimental", "effort"):
            if k in fm:
                fail(f"{where}: Claude Code-only key {k!r} left")
    roster_path = out / "ROSTER.md"
    roster_doc = roster_path.read_text(encoding="utf-8") if roster_path.is_file() else ""
    if "| Seat(s) | `model:` |" not in roster_doc:
        fail("ROSTER.md: no seat-to-model table")
    marker = out / MARKER
    root = ROOT_TOKEN
    if marker.is_file():
        try:
            root = json.loads(marker.read_text(encoding="utf-8"))["root"]
        except (OSError, ValueError, KeyError, TypeError) as e:
            fail(f"{MARKER}: unreadable ({e!r})")
    else:
        fail(f"{MARKER}: missing; build the tree with build-pi.sh")
    for f in sorted(out.rglob("*")):
        if not f.is_file() or not is_text(f) or f.name == MARKER:
            continue
        rel = f.relative_to(out).as_posix()
        text = f.read_text(encoding="utf-8")
        if "CLAUDE_PLUGIN_ROOT" in text:
            fail(f"{rel}: CLAUDE_PLUGIN_ROOT left")
        for mm in re.finditer(re.escape(root) + r"/([A-Za-z0-9_./-]+)", text):
            # a sentence's closing comma or full stop is not part of the path; `..` and `...` are
            path = re.sub(r"(?<=[^./])[.,]$", "", mm.group(1))
            # resolved, so `..` or a second slash cannot point the check outside the package
            target = (out / path).resolve()
            if not target.is_relative_to(out.resolve()) or not target.exists():
                fail(f"{rel}: {root}/{path} is not in the package"); break
        if f.suffix != ".md":
            continue
        if not rel.startswith(MODEL_VOCABULARY):
            for mm in CLAUDE_MODEL_LEFT.finditer(text):
                fail(f"{rel}: Claude model name {mm.group(0)!r} left"); break
        if not rel.startswith(OWN_VOCABULARY):
            for mm in re.finditer(r"`(" + "|".join(sorted(CLAUDE_ONLY)) + r")`", text):
                fail(f"{rel}: Claude Code tool name {mm.group(0)} left"); break
        if root == ROOT_TOKEN and ROOT_TOKEN in text and "kru package directory" not in text:
            fail(f"{rel}: {ROOT_TOKEN} with no note saying what it is")
    if bad:
        print("\n".join(f"check: {b}" for b in bad), file=sys.stderr)
        sys.exit(1)
    print(f"check ok: {len(got)} skills, {len(seats)} seats on {len({SEAT_MODELS[s] for s in src_seats})} "
          f"roster models, no hooks")

def find_pi():
    named = os.environ.get("PI_BIN")
    if named:
        # a bare name is looked up on PATH, a path is taken as is; which() rejects a directory
        found = shutil.which(named)
        if not found:
            die(f"PI_BIN={named} is not an executable file")
        return os.path.abspath(found)  # live-check runs Pi from a temp dir
    return shutil.which("pi")

def live_check(out, pi=None):
    """load the tree in a real Pi with a throwaway agent dir; read its skills back over RPC."""
    pi = pi or find_pi()
    if not pi:
        die("live-check: no Pi CLI (set PI_BIN or put pi on PATH)")
    out = Path(out).resolve()
    want = sorted(f"skill:kru:{p.parent.name}" for p in (out / "skills").glob("*/SKILL.md"))
    if not want or not (out / MARKER).is_file():
        die(f"live-check: {out} is not a kru-pi build (no build marker or no skills/*/SKILL.md)")
    with tempfile.TemporaryDirectory(prefix="kru-pi-live.") as home:
        env = {**os.environ, "PI_OFFLINE": "1", "PI_SKIP_VERSION_CHECK": "1"}
        env.pop("PI_CODING_AGENT_DIR", None)
        cmd = [pi, "--agent-dir", home, "--mode", "rpc", "--no-session", "--no-extensions",
               "--no-context-files", "-e", str(out)]
        req = json.dumps({"id": "c", "type": "get_commands"}) + "\n"
        try:
            p = subprocess.run(cmd, input=req, capture_output=True, text=True, env=env, cwd=home, timeout=120)
        except subprocess.TimeoutExpired:
            die("live-check: Pi did not answer get_commands within 120 s")
        except OSError as e:
            die(f"live-check: could not run {pi}: {e}")
        resp = None
        for line in p.stdout.splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if o.get("type") == "response" and o.get("command") == "get_commands":
                resp = o
        if not resp or not resp.get("success"):
            die(f"live-check: no get_commands response (exit {p.returncode}): {p.stderr.strip()[-400:]}")
        got = sorted(c["name"] for c in resp["data"]["commands"]
                     if c.get("source") == "skill" and c["name"].startswith("skill:kru:"))
        if got != want:
            missing = sorted(set(want) - set(got))
            die(f"live-check: Pi loaded {len(got)} of {len(want)} kru skills; missing {missing[:8]}")
    print(f"live-check ok: Pi loaded all {len(got)} kru skills from {out}")

def verify():
    pi = find_pi()
    with tempfile.TemporaryDirectory(prefix="kru-pi-verify.") as d:
        for name, root in (("symbolic", None), ("resolved", str(Path(d) / "resolved"))):
            out = Path(d) / name
            build_tree_into(out, root)
            check(out)
            if pi:
                live_check(out, pi)
    if not pi:
        print("verify: no Pi CLI found; live-check skipped (set PI_BIN to run it)", file=sys.stderr)

def build_tree_into(out, root):
    out.mkdir(parents=True)
    build_tree(out, root or ROOT_TOKEN)

# ---- arguments --------------------------------------------------------------------------------

def usage(code):
    text = (REPO / "scripts/build-pi.sh").read_text(encoding="utf-8").split("\n")
    head = [l[2:] for l in itertools.takewhile(lambda l: l.startswith("#"), text[1:])]
    print("\n".join(head), file=sys.stdout if code == 0 else sys.stderr)
    sys.exit(code)

args = sys.argv[1:]
if not args or args[0] in ("-h", "--help"):
    usage(0 if args else 64)
if args[0] in ("--check", "--live-check"):
    if len(args) != 2:
        usage(64)
    load_models()
    (check if args[0] == "--check" else live_check)(args[1])
    sys.exit(0)
if args[0] == "--verify":
    if len(args) != 1:
        usage(64)
    load_models()
    verify(); sys.exit(0)
if args[0] == "--root":
    if len(args) != 3 or not args[1].startswith("/"):
        usage(64)
    EXPLICIT_ROOT = args[1].rstrip("/") or "/"
    args = args[2:]
if len(args) != 1 or args[0].startswith("-"):
    usage(64)
load_models()
build(Path(args[0]), EXPLICIT_ROOT or ROOT_TOKEN)
PY
