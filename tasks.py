#!/usr/bin/env python3
"""Read and edit Obsidian Tasks (emoji format) for the Omarchy bar widget.

Standard library only. Every command prints exactly one JSON line on stdout:
{"ok": true, ...} or {"ok": false, "error": "<code>", "detail": "..."}.

    tasks.py scan   <vault> [--paths "A/, B.md"] [--no-global-filter] [--done]
    tasks.py set    <vault> <file> <line> <status-symbol>   stdin: {"expected": "<line>"}
    tasks.py add    <vault> <inbox-note>                     stdin: {"text": "<text>"}
    tasks.py config <vault>

Task text never travels in argv: `set` and `add` read it as one JSON line on
stdin, so it does not show in /proc/<pid>/cmdline to other local accounts.

Edits are conditional: `set` rewrites a line only if it still reads exactly
like "expected", so a change made meanwhile in Obsidian is never
overwritten (the answer is then "stale" and the widget rescans). Files are
replaced atomically and keep their line endings.

Writes never go back through a pathname: the note's folder is opened once,
one component at a time from the vault with O_NOFOLLOW, and the note is read,
the temporary file created and the rename done relative to that folder's
descriptor. A folder swapped for a symlink meanwhile cannot redirect them.
"""

import datetime as _dt
import json
import os
import re
import secrets
import select
import stat
import sys

MAX_FILES = 20000
MAX_FILE_BYTES = 2 * 1024 * 1024
MAX_TASKS = 2000
MAX_TEXT = 500
SKIP_DIRS = {".obsidian", ".git", ".trash", "node_modules", ".stfolder"}

DEFAULT_STATUSES = [
    {"symbol": " ", "name": "Todo", "next": "x", "type": "TODO"},
    {"symbol": "x", "name": "Done", "next": " ", "type": "DONE"},
    {"symbol": "/", "name": "In Progress", "next": "x", "type": "IN_PROGRESS"},
    {"symbol": "-", "name": "Cancelled", "next": " ", "type": "CANCELLED"},
]
STATUS_TYPES = {"TODO", "DONE", "IN_PROGRESS", "CANCELLED", "NON_TASK", "ON_HOLD"}

VS = "️?"  # optional emoji variation selector
DATE = r"(\d{4}-\d{2}-\d{2})"
FIELD_RES = {
    "due": re.compile("(?:\U0001F4C5|\U0001F4C6|\U0001F5D3)" + VS + r"\s*" + DATE),
    "scheduled": re.compile("(?:⏳|⌛)" + VS + r"\s*" + DATE),
    "start": re.compile("\U0001F6EB" + VS + r"\s*" + DATE),
    "created": re.compile("➕" + VS + r"\s*" + DATE),
    "done": re.compile("✅" + VS + r"\s*" + DATE),
    "cancelled": re.compile("❌" + VS + r"\s*" + DATE),
}
DONE_FIELD_RE = re.compile(r"\s*✅" + VS + r"\s*\d{4}-\d{2}-\d{2}")
CANCELLED_FIELD_RE = re.compile(r"\s*❌" + VS + r"\s*\d{4}-\d{2}-\d{2}")
RECURRENCE_RE = re.compile("\U0001F501" + VS + r"\s*([a-zA-Z0-9, !]+?)(?=\s*(?:[\U0001F300-\U0001FAFF←-⯿]|\^[\w-]+\s*$|$))")
PRIORITIES = [  # (emoji, value) highest first; value 0 = none
    ("\U0001F53A", 5), ("⏫", 4), ("\U0001F53C", 3), ("\U0001F53D", 1), ("⏬", 0),
]
PRIORITY_RE = re.compile("(\U0001F53A|⏫|\U0001F53C|\U0001F53D|⏬)" + VS)
BLOCK_LINK_RE = re.compile(r"\s\^[A-Za-z0-9-]+\s*$")
TAG_RE = re.compile(r"(?<![\w&/])#[^\s#,;:!?()\[\]{}\"'`<>|]+")
TASK_RE = re.compile(r"^((?:\s*>)*\s*(?:[-*+]|\d+[.)]) +\[)(.)(\] +)(.*)$")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
# Every field emoji, to strip them from the description shown in the widget.
FIELD_STRIP_RE = re.compile(
    "(?:\U0001F4C5|\U0001F4C6|\U0001F5D3|⏳|⌛|\U0001F6EB|➕|✅|❌)" + VS + r"\s*\d{4}-\d{2}-\d{2}"
    "|\U0001F501" + VS + r"[^\U0001F300-\U0001FAFF←-⯿]*"
    "|(?:\U0001F194|⛔|\U0001F3C1)" + VS + r"\s*[\w,-]*"
    "|(?:\U0001F53A|⏫|\U0001F53C|\U0001F53D|⏬)" + VS
)


class Failure(Exception):
    def __init__(self, code, detail=""):
        super().__init__(code)
        self.code = code
        self.detail = detail


def emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n")


STDIN_TIMEOUT = 10


def read_payload(*keys):
    """One JSON object on stdin's first line; returns its string fields `keys`."""
    ready, _, _ = select.select([sys.stdin], [], [], STDIN_TIMEOUT)
    if not ready:
        raise Failure("usage", "no input on stdin")
    line = sys.stdin.readline(64 * 1024)
    try:
        obj = json.loads(line)
    except ValueError:
        raise Failure("usage", "bad input on stdin")
    if not isinstance(obj, dict):
        raise Failure("usage", "bad input on stdin")
    values = []
    for key in keys:
        value = obj.get(key)
        if not isinstance(value, str):
            raise Failure("usage", "missing " + key)
        values.append(value)
    return values


def today():
    override = os.environ.get("OBSIDIAN_TASKS_TODAY", "")
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", override):
        return override
    return _dt.date.today().isoformat()


# ------------------------------------------------------------------ vault

def resolve_vault(vault):
    path = os.path.realpath(os.path.expanduser(vault or ""))
    if not vault or not os.path.isdir(path):
        raise Failure("noVault", vault or "")
    return path


def inside(vault, rel):
    """Absolute path of `rel` inside the vault, or a Failure if it escapes."""
    rel = (rel or "").strip().lstrip("/")
    full = os.path.realpath(os.path.join(vault, rel))
    if full != vault and not full.startswith(vault + os.sep):
        raise Failure("outsideVault", rel)
    return full


def read_config(vault):
    """The Tasks plugin settings that matter here, with Tasks' own defaults."""
    cfg = {
        "globalFilter": "",
        "removeGlobalFilter": False,
        "setDoneDate": True,
        "setCancelledDate": True,
        "setCreatedDate": False,
        "statuses": [dict(s) for s in DEFAULT_STATUSES],
        "tasksPlugin": False,
        "advancedUri": os.path.isdir(os.path.join(vault, ".obsidian", "plugins", "obsidian-advanced-uri")),
    }
    path =os.path.join(vault, ".obsidian", "plugins", "obsidian-tasks-plugin", "data.json")
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return cfg
    if not isinstance(data, dict):
        return cfg
    cfg["tasksPlugin"] = True
    gf = data.get("globalFilter")
    if isinstance(gf, str):
        cfg["globalFilter"] = gf.strip()[:100]
    for key in ("removeGlobalFilter", "setDoneDate", "setCancelledDate", "setCreatedDate"):
        if isinstance(data.get(key), bool):
            cfg[key] = data[key]
    settings = data.get("statusSettings")
    if isinstance(settings, dict):
        found = []
        seen = set()
        for group in ("coreStatuses", "customStatuses"):
            for s in settings.get(group) or []:
                if not isinstance(s, dict):
                    continue
                sym = s.get("symbol")
                if not isinstance(sym, str) or len(sym) != 1 or sym in seen:
                    continue
                nxt = s.get("nextStatusSymbol")
                typ = s.get("type") if s.get("type") in STATUS_TYPES else "TODO"
                found.append({
                    "symbol": sym,
                    "name": str(s.get("name") or sym)[:40],
                    "next": nxt if isinstance(nxt, str) and len(nxt) == 1 else "x",
                    "type": typ,
                })
                seen.add(sym)
        if found:
            cfg["statuses"] = found
    return cfg


def status_map(cfg):
    return {s["symbol"]: s for s in cfg["statuses"]}


def status_type(cfg, symbol):
    s = status_map(cfg).get(symbol)
    if s:
        return s["type"]
    return "DONE" if symbol in ("x", "X") else "TODO"


# ------------------------------------------------------------------ parsing

def has_global_filter(body, gf):
    if not gf:
        return True
    return re.search(r"(?:^|\s)" + re.escape(gf) + r"(?=\s|$|/)", body) is not None


def parse_task(line, cfg, use_filter=True):
    """The fields of a task line, or None when the line is not a task."""
    m = TASK_RE.match(line)
    if not m:
        return None
    symbol, body = m.group(2), m.group(4)
    gf = cfg["globalFilter"] if use_filter else ""
    if not has_global_filter(body, gf):
        return None
    fields = {}
    for name, rx in FIELD_RES.items():
        fm = rx.search(body)
        fields[name] = fm.group(1) if fm else ""
    pm = PRIORITY_RE.search(body)
    priority = 2  # Tasks' "normal"
    if pm:
        priority = dict(PRIORITIES)[pm.group(1)]
    rm = RECURRENCE_RE.search(body)
    desc = FIELD_STRIP_RE.sub("", body)
    desc = BLOCK_LINK_RE.sub("", desc)
    if cfg["globalFilter"] and cfg["removeGlobalFilter"]:
        desc = re.sub(r"(?:^|\s)" + re.escape(cfg["globalFilter"]) + r"(?=\s|$)", " ", desc)
    desc = re.sub(r"\s+", " ", desc).strip()
    if not desc:
        return None  # an empty checkbox, as Tasks also ignores
    tags =[t for t in TAG_RE.findall(body) if t != cfg["globalFilter"]][:20]
    # Tags are shown on the row's second line only, not in the text. A task
    # made of tags alone keeps them, so it is not left blank.
    bare = TAG_RE.sub(lambda m: m.group(0) if m.group(0) == cfg["globalFilter"] else " ", desc)
    bare = re.sub(r"\s+", " ", bare).strip()
    if bare:
        desc = bare
    return {
        "status": symbol,
        "statusType": status_type(cfg, symbol),
        "description": desc[:MAX_TEXT],
        "tags": tags,
        "priority": priority,
        "recurring": bool(rm),
        "recurrence": rm.group(1).strip()[:80] if rm else "",
        **fields,
    }


def iter_markdown(vault, roots):
    count = 0
    stack = []
    for rel in roots:
        full = inside(vault, rel)
        if os.path.isfile(full) and full.endswith(".md"):
            yield full
            count += 1
        elif os.path.isdir(full):
            stack.append(full)
    while stack:
        d = stack.pop()
        try:
            entries = list(os.scandir(d))
        except OSError:
            continue
        entries.sort(key=lambda e: e.name, reverse=True)
        for e in entries:
            if e.name.startswith(".") or e.name in SKIP_DIRS:
                continue
            try:
                if e.is_dir(follow_symlinks=False):
                    stack.append(e.path)
                elif e.name.endswith(".md") and e.is_file():
                    count += 1
                    if count > MAX_FILES:
                        return
                    yield e.path
            except OSError:
                continue


CANDIDATE_RE = re.compile(r"^[ \t>]*(?:[-*+]|\d+[.)]) +\[.\] [^\r\n]*", re.M)


def task_lines(text):
    """(line number from 1, line) for lines outside code fences and frontmatter."""
    if "```" not in text and "~~~" not in text and not text.startswith("---"):
        # Fast path: no fence, no frontmatter. Jump straight to candidate lines.
        pos = 0
        number = 1
        for m in CANDIDATE_RE.finditer(text):
            number += text.count("\n", pos, m.start())
            pos = m.start()
            yield number, m.group(0)
        return
    lines = text.splitlines()
    fence = None
    start = 0
    if lines and lines[0].strip() == "---":
        for i in range(1, min(len(lines), 200)):
            if lines[i].strip() in ("---", "..."):
                start = i + 1
                break
    for i in range(start, len(lines)):
        line = lines[i]
        if "`" in line or "~" in line:
            fm = FENCE_RE.match(line)
            if fm:
                if fence is None:
                    fence = fm.group(1)
                elif fm.group(1) == fence:
                    fence = None
                continue
        if fence is None and "] " in line:
            yield i + 1, line


def split_paths(spec):
    parts = [p.strip() for p in re.split(r"[,\n;]", spec or "")]
    return [p for p in parts if p] or [""]


def scan(vault, paths, use_filter, include_done):
    cfg = read_config(vault)
    gf = cfg["globalFilter"] if use_filter else ""
    tasks = []
    truncated = False
    for full in iter_markdown(vault, split_paths(paths)):
        try:
            if os.path.getsize(full) > MAX_FILE_BYTES:
                continue
            with open(full, encoding="utf-8", errors="replace", newline="") as fh:
                text = fh.read()
        except OSError:
            continue
        if "] " not in text or (gf and gf not in text):
            continue
        rel = os.path.relpath(full, vault)
        for number, line in task_lines(text):
            t = parse_task(line, cfg, use_filter)
            if not t:
                continue
            if not include_done and t["statusType"] in ("DONE", "CANCELLED", "NON_TASK"):
                continue
            t["file"] = rel
            t["line"] = number
            t["raw"] = line
            tasks.append(t)
            if len(tasks) >= MAX_TASKS:
                truncated = True
                break
        if truncated:
            break
    return {
        "ok": True,
        "vault": os.path.basename(vault),
        "today": today(),
        "tasks": tasks,
        "truncated": truncated,
        "config": public_config(cfg),
    }


MAX_NOTES = 5000


def list_notes(vault, use_filter):
    """Every note of the vault with its number of open tasks, and every folder
    with the total of its notes: what the settings screen offers to pick."""
    cfg = read_config(vault)
    gf = cfg["globalFilter"] if use_filter else ""
    notes = []
    folders = {}
    truncated = False
    for full in iter_markdown(vault, [""]):
        rel = os.path.relpath(full, vault)
        count = 0
        try:
            if os.path.getsize(full) <= MAX_FILE_BYTES:
                with open(full, encoding="utf-8", errors="replace", newline="") as fh:
                    text = fh.read()
                if "] " in text and (not gf or gf in text):
                    for _, line in task_lines(text):
                        t = parse_task(line, cfg, use_filter)
                        if t and t["statusType"] not in ("DONE", "CANCELLED", "NON_TASK"):
                            count += 1
        except OSError:
            pass
        notes.append({"path": rel, "tasks": count})
        folder = os.path.dirname(rel)
        while folder:
            folders[folder] = folders.get(folder, 0) + count
            folder = os.path.dirname(folder)
        if len(notes) >= MAX_NOTES:
            truncated = True
            break
    notes.sort(key=lambda n: n["path"].lower())
    return {
        "ok": True,
        "notes": notes,
        "folders": [{"path": f, "tasks": c} for f, c in sorted(folders.items(), key=lambda x: x[0].lower())],
        "truncated": truncated,
        "config": public_config(cfg),
    }


def public_config(cfg):
    return {
        "globalFilter": cfg["globalFilter"],
        "statuses": cfg["statuses"],
        "tasksPlugin": cfg["tasksPlugin"],
        "advancedUri": cfg["advancedUri"],
    }


# ------------------------------------------------------------------ editing

def with_status(line, cfg, new_symbol):
    """The line with its checkbox set to `new_symbol` and done/cancelled dates kept in step."""
    m = TASK_RE.match(line)
    if not m:
        raise Failure("notATask")
    prefix, close, body = m.group(1), m.group(3), m.group(4)
    new_type = status_type(cfg, new_symbol)
    body = DONE_FIELD_RE.sub("", body)
    body = CANCELLED_FIELD_RE.sub("", body)
    stamp = ""
    if new_type == "DONE" and cfg["setDoneDate"]:
        stamp = " ✅ " + today()
    elif new_type == "CANCELLED" and cfg["setCancelledDate"]:
        stamp = " ❌ " + today()
    if stamp:
        link = BLOCK_LINK_RE.search(body)
        if link:
            body = body[:link.start()].rstrip() + stamp + body[link.start():]
        else:
            body = body.rstrip() + stamp
    return prefix + new_symbol + close + body


DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


def note_parts(rel):
    """The components of a note path relative to the vault, or a Failure."""
    rel = (rel or "").strip().lstrip("/")
    parts = [p for p in rel.split("/") if p not in ("", ".")]
    if not parts or ".." in parts:
        raise Failure("outsideVault", rel)
    return parts


def open_note_dir(vault, parts, create=False):
    """A descriptor on the folder holding the note, walked from the vault one
    component at a time without following symlinks. Missing folders are
    created when `create` is set."""
    fd = os.open(vault, DIR_FLAGS)
    try:
        for name in parts[:-1]:
            if create:
                try:
                    os.mkdir(name, 0o777, dir_fd=fd)
                except FileExistsError:
                    pass
            try:
                nxt = os.open(name, DIR_FLAGS, dir_fd=fd)
            except OSError:
                # Missing, or ELOOP / ENOTDIR: a symlink or a file where a
                # folder should be. Never followed.
                raise Failure("noFile", "/".join(parts))
            os.close(fd)
            fd = nxt
        return fd
    except BaseException:
        os.close(fd)
        raise


def read_note(dir_fd, name, rel, missing_ok=False):
    """(text, mode) of the regular file `name` in `dir_fd`; (None, None) when
    it does not exist and `missing_ok`. Symlinks are refused."""
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK, dir_fd=dir_fd)
    except FileNotFoundError:
        if missing_ok:
            return None, None
        raise Failure("noFile", rel)
    except OSError:
        raise Failure("noFile", rel)
    with os.fdopen(fd, "r", encoding="utf-8", newline="") as fh:
        st = os.fstat(fh.fileno())
        if not stat.S_ISREG(st.st_mode):
            raise Failure("noFile", rel)
        if st.st_size > MAX_FILE_BYTES:
            raise Failure("noFile", rel)
        return fh.read(), st.st_mode & 0o7777


def atomic_write(dir_fd, name, data, mode=None):
    """Replace `name` in `dir_fd` with `data` through a temporary file in the
    same folder. `mode` is the replaced file's, or None for a new note."""
    for _ in range(10):
        tmp = ".tasks-" + secrets.token_hex(8) + ".tmp"
        try:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                         0o600, dir_fd=dir_fd)
            break
        except FileExistsError:
            continue
    else:
        raise Failure("io", "no temporary file")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(data)
            fh.flush()
            if mode is None:
                umask = os.umask(0)
                os.umask(umask)
                mode = 0o666 & ~umask
            os.fchmod(fh.fileno(), mode)
            os.fsync(fh.fileno())
        os.replace(tmp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except BaseException:
        try:
            os.unlink(tmp, dir_fd=dir_fd)
        except OSError:
            pass
        raise


def set_status(vault, rel, number, expected, new_symbol):
    if len(new_symbol) != 1 or new_symbol in "\r\n]":
        raise Failure("badStatus", new_symbol)
    cfg = read_config(vault)
    parts = note_parts(rel)
    if not parts[-1].endswith(".md"):
        raise Failure("noFile", rel)
    dir_fd = open_note_dir(vault, parts)
    try:
        return _set_status(dir_fd, parts[-1], rel, number, expected, new_symbol, cfg)
    finally:
        os.close(dir_fd)


def _set_status(dir_fd, name, rel, number, expected, new_symbol, cfg):
    text, mode = read_note(dir_fd, name, rel)
    lines = text.splitlines(keepends=True)
    idx = number - 1
    if idx < 0 or idx >= len(lines):
        raise Failure("stale")
    current = lines[idx]
    body = current.rstrip("\r\n")
    ending = current[len(body):]
    if body != expected:
        raise Failure("stale")
    task = parse_task(body, cfg, use_filter=False)
    if task is None:
        raise Failure("notATask")
    if task["recurring"] and status_type(cfg, new_symbol) == "DONE":
        raise Failure("recurring")
    updated = with_status(body, cfg, new_symbol)
    lines[idx] = updated + ending
    atomic_write(dir_fd, name, "".join(lines), mode)
    return {"ok": True, "file": rel, "line": number, "raw": updated}


# ------------------------------------------------------------------ adding

WEEKDAYS = {
    "lun": 0, "lundi": 0, "mon": 0, "monday": 0,
    "mar": 1, "mardi": 1, "tue": 1, "tuesday": 1,
    "mer": 2, "mercredi": 2, "wed": 2, "wednesday": 2,
    "jeu": 3, "jeudi": 3, "thu": 3, "thursday": 3,
    "ven": 4, "vendredi": 4, "fri": 4, "friday": 4,
    "sam": 5, "samedi": 5, "sat": 5, "saturday": 5,
    "dim": 6, "dimanche": 6, "sun": 6, "sunday": 6,
}
RELATIVE = {
    "auj": 0, "aujourdhui": 0, "aujourd'hui": 0, "today": 0, "tod": 0,
    "demain": 1, "dem": 1, "tomorrow": 1, "tom": 1,
    "apresdemain": 2, "après-demain": 2, "apres-demain": 2,
}
SHORTHAND_DATE_RE = re.compile(r"(?:^|\s)@(\S+)")
SHORTHAND_PRIO_RE = re.compile(r"(?:^|\s)(!{1,3})(?=\s|$)")


def shorthand_date(token, base):
    t = token.lower()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", t):
        try:
            _dt.date.fromisoformat(t)
            return t
        except ValueError:
            return None
    if t in RELATIVE:
        return (base + _dt.timedelta(days=RELATIVE[t])).isoformat()
    if t in WEEKDAYS:
        delta = (WEEKDAYS[t] - base.weekday()) % 7 or 7
        return (base + _dt.timedelta(days=delta)).isoformat()
    m = re.fullmatch(r"\+(\d{1,3})([jdsw]?)", t)
    if m:
        n = int(m.group(1)) * (7 if m.group(2) in ("s", "w") else 1)
        return (base + _dt.timedelta(days=n)).isoformat()
    return None


def build_task(text, cfg):
    """The Tasks line for quick-entry text: `Call Paul @tomorrow !!`."""
    text = re.sub(r"[\x00-\x1f\x7f]+", " ", text or "").strip()[:MAX_TEXT]
    base = _dt.date.fromisoformat(today())
    due = ""
    for m in list(SHORTHAND_DATE_RE.finditer(text)):
        d = shorthand_date(m.group(1), base)
        if d:
            due = d
            text = text.replace(m.group(0), " ", 1)
    prio = ""
    pm = SHORTHAND_PRIO_RE.search(text)
    if pm:
        prio = {"!!!": "⏫", "!!": "\U0001F53C", "!": "\U0001F53D"}[pm.group(1)]
        text = text[:pm.start()] + " " + text[pm.end():]
    desc = re.sub(r"\s+", " ", text).strip()
    if not desc:
        raise Failure("empty")
    parts = []
    gf = cfg["globalFilter"]
    if gf and not has_global_filter(desc, gf):
        parts.append(gf)
    parts.append(desc)
    if prio:
        parts.append(prio)
    if cfg["setCreatedDate"]:
        parts.append("➕ " + base.isoformat())
    if due:
        parts.append("\U0001F4C5 " + due)
    return "- [ ] " + " ".join(parts)


def add_task(vault, inbox, text):
    cfg = read_config(vault)
    rel = (inbox or "Inbox.md").strip()
    if not rel.endswith(".md"):
        rel += ".md"
    parts = note_parts(rel)
    line = build_task(text, cfg)
    dir_fd = open_note_dir(vault, parts, create=True)
    try:
        existing, mode = read_note(dir_fd, parts[-1], rel, missing_ok=True)
        existing = existing or ""
        ending = "\r\n" if "\r\n" in existing else "\n"
        if existing and not existing.endswith(("\n", "\r")):
            existing += ending
        number = len(existing.splitlines()) + 1
        atomic_write(dir_fd, parts[-1], existing + line + ending, mode)
    finally:
        os.close(dir_fd)
    return {"ok": True, "file": "/".join(parts), "line": number, "raw": line}


# ------------------------------------------------------------------ main

def main(argv):
    if len(argv) < 2:
        raise Failure("usage")
    cmd = argv[0]
    vault = resolve_vault(argv[1])
    rest = argv[2:]
    if cmd == "scan":
        paths = ""
        use_filter = True
        include_done = False
        i = 0
        while i < len(rest):
            if rest[i] == "--paths" and i + 1 < len(rest):
                paths = rest[i + 1]
                i += 2
                continue
            if rest[i] == "--no-global-filter":
                use_filter = False
            elif rest[i] == "--done":
                include_done = True
            i += 1
        return scan(vault, paths, use_filter, include_done)
    if cmd == "set" and len(rest) == 3:
        try:
            number = int(rest[1])
        except ValueError:
            raise Failure("usage")
        expected, = read_payload("expected")
        return set_status(vault, rest[0], number, expected, rest[2])
    if cmd == "add" and len(rest) == 1:
        text, = read_payload("text")
        return add_task(vault, rest[0], text)
    if cmd == "notes":
        return list_notes(vault, "--no-global-filter" not in rest)
    if cmd == "config":
        return {"ok": True, "config": public_config(read_config(vault))}
    raise Failure("usage")


if __name__ == "__main__":
    try:
        emit(main(sys.argv[1:]))
    except Failure as f:
        emit({"ok": False, "error": f.code, "detail": str(f.detail)[:200]})
    except OSError as e:
        emit({"ok": False, "error": "io", "detail": str(e)[:200]})
