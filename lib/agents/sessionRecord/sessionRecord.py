"""One record per agent session: its workstream id, the plan it works on and the steps of it the session worked on,
other plans it also did work for, the harness running it and where it was launched from, the session it continues, when it handed its work on to
a later session, and its lifecycle state.

Each record is `<sessionId>.json` in `default_dir()`. Python callers import this module; pwsh callers
run it as a CLI (`set`, `focus`, `get`, `dir`, `lifecycle`), except
the reads agent-statusline.ps1 and pl need, which read the files directly (sessionWorkstream.ps1's
Read-SessionWorkstreamId, Get-SessionPlanFile and Get-SessionRecords).

Two writers updating one session's record at the same moment can lose one update: each reads, merges and
replaces the whole file.
"""
import argparse
import json
import os
import re
import sys
import tempfile
from collections.abc import Callable, Iterable
from datetime import datetime, timezone
from pathlib import Path

FIELDS = ("workstreamId", "planFile", "harness", "launchCwd", "continuedFrom", "handedOff", "lifecycle")

# A session's place in the working set, which changes only when the user says so. `running` is no state: each tool
# derives it from its harness (a lock file, a process scan).
LIFECYCLE_STATES = ("open", "paused", "temp", "archived")

# Fields holding a path a reader compares or launches in: stored as the real path, so a value written from the
# sandbox account's shell (where the repos are junctions) names the primary account's path.
_REAL_PATH_FIELDS = ("launchCwd",)

# Get-PlanStepId's pattern (prat/lib/agents/PlanState.ps1), which pl compares these labels with.
_STEP_LABEL = re.compile(r"^(Step\s+[^\s:]+)")

# sessionWorkstream.ps1's Get-SessionWorkstreamDir names the same dir; sessionWorkstream.Tests.ps1 checks they agree.
_DEFAULT_DIR = Path(os.path.abspath(__file__)).parents[3] / "auto" / "sessionWorkstreams"

# Dirs read after the record dir, for a session with no record there: where records lived before this library
# moved into prat (another layer's auto/sessionWorkstreams). A caller that knows the layers sets it;
# sessionWorkstream.ps1 passes --legacy-dir. Writes go only to the record dir, so a record moves on its next update
# and the rest age out. Can go from 2027-04-01: 120 days, the longest retention these records get.
LEGACY_DIRS: list[Path] = []

_SESSION_ID = re.compile(r"^[A-Za-z0-9_-]+$")
_CONTROL = re.compile(r"[\x00-\x1f\x7f]")
_DISPLAY_MAX_LENGTH = 40

# path -> (mtime_ns, size, parsed record): a statusline can re-render several times a second.
_record_cache: dict[str, tuple[int, int, dict]] = {}


def default_dir() -> Path:
    return _DEFAULT_DIR


def read(session_id: str, record_dir: Path | str | None = None) -> dict:
    """Every field recorded for the session; {} when it has no record."""
    for path, parse in _candidates(session_id, record_dir):
        if path.exists():
            return parse(path.read_text(encoding="utf-8"))
    return {}


def update(session_id: str, changes: dict[str, str], record_dir: Path | str | None = None, *,
           add_steps: Iterable[str] = (), add_related_plans: Iterable[str] = ()) -> None:
    """Sets each field in `changes`; an empty value removes the field, and a record left with no fields is
    deleted. Appends each of `add_steps` to `steps` as its label (`step_label`), unless already listed, and each of
    `add_related_plans` to `relatedPlans` as its real path, unless it's listed or is the record's `planFile`. Always
    writes the .json form, and deletes a legacy .txt."""
    unknown = set(changes) - set(FIELDS)
    if unknown:
        raise ValueError(f"Unknown field(s): {', '.join(sorted(unknown))}")
    _check_lifecycle(changes.get("lifecycle") or "open")
    json_path, txt_path = _paths(session_id, record_dir)
    record = read(session_id, record_dir)
    for field, value in changes.items():
        if value:
            record[field] = _real_path(value) if field in _REAL_PATH_FIELDS else value
        else:
            record.pop(field, None)
    steps = record.get("steps", [])
    for step in add_steps:
        label = step_label(step)
        if label and label.casefold() not in (s.casefold() for s in steps):
            steps = [*steps, label]
    if steps:
        record["steps"] = steps
    related = record.get("relatedPlans", [])
    for plan in add_related_plans:
        held = [*related, *([record["planFile"]] if record.get("planFile") else [])]
        if not any(_same_path(plan, h) for h in held):
            related = [*related, _real_path(plan)]
    if related:
        record["relatedPlans"] = related
    if record:
        json_path.parent.mkdir(parents=True, exist_ok=True)
        # Replaced whole, so a reader (the statusline polls) never sees a half-written file.
        fd, tmp = tempfile.mkstemp(dir=json_path.parent, prefix=f"{session_id}.", suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(record, f, indent=2)
            os.replace(tmp, json_path)
        except BaseException:
            os.unlink(tmp)
            raise
    else:
        json_path.unlink(missing_ok=True)
    txt_path.unlink(missing_ok=True)


def step_label(step: str) -> str:
    """The `Step N` label a step is known by across a title rename: PlanState.ps1's Get-PlanStepId, keeping the
    written case. A ref that isn't a step heading is kept whole; whitespace is collapsed either way."""
    m = _STEP_LABEL.match(step.strip())
    return " ".join((m.group(1) if m else step).split())


def focus(session_id: str, *, plan_file: str | None = None, workstream_id: str | None = None,
          continued_from: str | None = None, step: str | None = None, related_plan: str | None = None,
          replace: bool = False, record_dir: Path | str | None = None) -> str:
    """Records what the session is about, once an agent recognizes it: the plan it works on, its workstream id,
    the session it continues, or any of them ("" clears), and a plan step it works on. Refuses, writing nothing,
    to change or clear a field that holds another value unless `replace`; setting the value already held is a
    no-op. A step is added to the ones the session worked on, and a related plan (one it also does work for) to
    its related plans, both never refused. A plan must exist, and is stored as its real path.

    `continued_from` is a session id or a unique prefix of one with a record. The predecessor's plan and
    workstream id fill in whichever of the two isn't passed. Returns a note for the caller to show when the
    predecessor had neither on record, else ""."""
    held = read(session_id, record_dir)
    for plan in (plan_file, related_plan):
        if plan and not os.path.isfile(plan):
            raise ValueError(f"No such plan file: '{plan}'")
    if plan_file:
        plan_file = _real_path(plan_file)
    note = ""
    if continued_from:
        continued_from, predecessor = _resolve_predecessor(session_id, continued_from, record_dir)
        # The predecessor's plan is a record's value already, so it isn't checked for existence: a plan
        # since moved to done/ is still what this session continues.
        if plan_file is None:
            plan_file = predecessor.get("planFile")
        if workstream_id is None:
            workstream_id = predecessor.get("workstreamId")
        if not predecessor.get("planFile") and not predecessor.get("workstreamId"):
            note = (f"Session {continued_from} has no plan or workstream id on record: only the link was "
                    "recorded.")
    changes: dict[str, str] = {}
    for field, value, same in (("planFile", plan_file, _same_path), ("workstreamId", workstream_id, str.__eq__),
                               ("continuedFrom", continued_from, str.__eq__)):
        current = held.get(field)
        if value is None or (current and value and same(current, value)) or (not current and not value):
            continue
        if current and not replace:
            raise ValueError(f"The session's {field} is already '{current}', not '{value}'. Changing it needs "
                             "--replace (-Replace), which is for when the user says so.")
        changes[field] = value
    if changes or step or related_plan:
        update(session_id, changes, record_dir, add_steps=[step] if step else [],
               add_related_plans=[related_plan] if related_plan else [])
    return note


_UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def _resolve_predecessor(session_id: str, ref: str, record_dir: Path | str | None) -> tuple[str, dict]:
    """The full id and record of the session `ref` names (`_resolve_session`), which mustn't be this session."""
    if _SESSION_ID.match(ref) and ref == session_id:
        raise ValueError(f"Session {session_id} can't continue itself.")
    predecessor = _resolve_session(ref, record_dir, exclude=session_id)
    return predecessor, read(predecessor, record_dir)


def _resolve_session(ref: str, record_dir: Path | str | None, exclude: str | None = None) -> str:
    """The full id of the session `ref` names: an exact id, else the one session other than `exclude` whose id it
    prefixes. A full UUID that matches no record is a session with none."""
    if not _SESSION_ID.match(ref):
        raise ValueError(f"Invalid session id: '{ref}'")
    ids = {p.stem for d in _dirs(record_dir) for pattern in (f"{ref}*.json", f"{ref}*.txt") for p in d.glob(pattern)}
    candidates = sorted(i for i in ids if _SESSION_ID.match(i) and i != exclude)
    if ref in candidates:
        candidates = [ref]
    if len(candidates) > 1:
        raise ValueError(f"Ambiguous session id '{ref}': matches {', '.join(candidates)}")
    if candidates:
        return candidates[0]
    if _UUID.match(ref):
        return ref
    raise ValueError(f"No session record matches '{ref}'. If that session has no record, pass its full id.")


def set_lifecycle(targets: Iterable[str], state: str, record_dir: Path | str | None = None) -> list[str]:
    """Sets the lifecycle state of the sessions `targets` name, and returns their ids. A target is a plan file, naming
    every session whose record has it as its plan, or else a session (`_resolve_session`). Every target is resolved
    before anything is written, so a bad one changes nothing."""
    _check_lifecycle(state)
    session_ids: list[str] = []
    for target in targets:
        if os.path.isfile(target):
            named = sorted(sid for sid, record in read_all(record_dir).items()
                           if isinstance(record.get("planFile"), str) and _same_path(record["planFile"], target))
            if not named:
                raise ValueError(f"No session record names plan '{target}'")
        else:
            named = [_resolve_session(target, record_dir)]
        session_ids += [sid for sid in named if sid not in session_ids]
    for sid in session_ids:
        update(sid, {"lifecycle": state}, record_dir)
    return session_ids


def _check_lifecycle(state: str) -> None:
    if state not in LIFECYCLE_STATES:
        raise ValueError(f"Invalid lifecycle state '{state}': expected one of {', '.join(LIFECYCLE_STATES)}")


def read_all(record_dir: Path | str | None = None) -> dict[str, dict]:
    """Every session's .json record, by session id: the record dir's, then the legacy dirs' for sessions it has none
    for. An unreadable record is skipped, as is a legacy .txt (which holds only a workstream id)."""
    records: dict[str, dict] = {}
    for d in _dirs(record_dir):
        if not d.is_dir():
            continue
        for path in d.glob("*.json"):
            if path.stem in records or not _SESSION_ID.match(path.stem):
                continue
            try:
                records[path.stem] = _from_json(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
    return records


def _real_path(path: str) -> str:
    return os.path.realpath(path).replace("\\", "/")


def _same_path(a: str, b: str) -> bool:
    return os.path.normcase(os.path.realpath(a)) == os.path.normcase(os.path.realpath(b))


def workstream_id(session_id: str | None, record_dir: Path | str | None = None) -> str:
    """The session's workstream id for display: its first line, control characters stripped, truncated
    with "..." past 40 characters (as Read-SessionWorkstreamId shows it). "" when there's none, or
    nothing to look it up by, or the record is unreadable: this runs on every statusline render."""
    value = _cached_record(session_id, record_dir).get("workstreamId")
    return _display_form(value) if isinstance(value, str) else ""


def plan_file(session_id: str | None, record_dir: Path | str | None = None) -> str:
    """The plan the session's record names; "" as for `workstream_id`, which it shares a cache with."""
    value = _cached_record(session_id, record_dir).get("planFile")
    return value if isinstance(value, str) else ""


def _cached_record(session_id: str | None, record_dir: Path | str | None) -> dict:
    """The session's record, re-read only when its file changed; {} when there's none or it's unreadable."""
    if not session_id or not _SESSION_ID.match(session_id):
        return {}
    for path, parse in _candidates(session_id, record_dir):
        try:
            st = os.stat(path)
        except OSError:
            continue
        key = str(path)
        cached = _record_cache.get(key)
        if cached and cached[0] == st.st_mtime_ns and cached[1] == st.st_size:
            return cached[2]
        try:
            record = parse(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}
        _record_cache[key] = (st.st_mtime_ns, st.st_size, record)
        return record
    return {}


def _paths(session_id: str, record_dir: Path | str | None) -> tuple[Path, Path]:
    """The session's .json and legacy .txt in the record dir: the files a write replaces."""
    (json_path, _), (txt_path, _) = _candidates(session_id, record_dir)[:2]
    return json_path, txt_path


def _candidates(session_id: str, record_dir: Path | str | None) -> list[tuple[Path, Callable[[str], dict]]]:
    """Each file the session's record may be in, in lookup order (the record dir, then LEGACY_DIRS), with the
    parser for its form."""
    if not session_id or not _SESSION_ID.match(session_id):
        raise ValueError(f"Invalid session id: '{session_id}'")
    return [(d / f"{session_id}{ext}", parse) for d in _dirs(record_dir)
            for ext, parse in ((".json", _from_json), (".txt", _from_txt))]


def _dirs(record_dir: Path | str | None) -> list[Path]:
    return [Path(record_dir) if record_dir is not None else default_dir(), *LEGACY_DIRS]


def _from_json(text: str) -> dict:
    record = json.loads(text)
    if not isinstance(record, dict):
        raise ValueError("A session record must be a JSON object")
    return record


# The legacy form: the workstream id alone, in <sessionId>.txt. Records written before 2026-11-30 may
# still be .txt; they age out under the 120-day sweep, so this branch (and sessionWorkstream.ps1's
# Read-SessionWorkstreamId .txt branch) can go from 2027-03-30.
def _from_txt(text: str) -> dict:
    return {"workstreamId": re.split(r"\r?\n", text)[0]}


def _display_form(value: str) -> str:
    line = _CONTROL.sub("", re.split(r"\r?\n", value)[0])
    if len(line) > _DISPLAY_MAX_LENGTH:
        line = line[:_DISPLAY_MAX_LENGTH - 3] + "..."
    return line


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="sessionRecord", description=__doc__.splitlines()[0])
    verbs = parser.add_subparsers(dest="verb", required=True)
    set_verb = verbs.add_parser("set", help="Set fields of a session's record; an empty value clears one.")
    focus_verb = verbs.add_parser("focus", help="Record the session's plan, workstream id or a step it works on; "
                                                "refuses to change a held value without --replace.")
    get_verb = verbs.add_parser("get", help="Print a session's record as JSON ({} when none).")
    verbs.add_parser("dir", help="Print the default record dir.")
    lifecycle_verb = verbs.add_parser("lifecycle", help="Set the lifecycle state of TARGETs' sessions.")
    lifecycle_verb.add_argument("state", choices=LIFECYCLE_STATES)
    lifecycle_verb.add_argument("targets", nargs="+", metavar="TARGET",
                                help="a plan file (every session whose record has it as its plan), or a session id "
                                     "or a unique prefix of one with a record")
    for verb in (set_verb, focus_verb, get_verb):
        verb.add_argument("session_id")
    for verb in (set_verb, focus_verb, get_verb, lifecycle_verb):
        verb.add_argument("--dir", dest="record_dir")
        verb.add_argument("--legacy-dir", dest="legacy_dirs", action="append", default=[],
                          help="A dir to read a record from when the record dir has none (LEGACY_DIRS); repeatable.")
    for verb in (set_verb, focus_verb):
        verb.add_argument("--workstream-id", dest="workstreamId")
        verb.add_argument("--plan-file", dest="planFile")
        verb.add_argument("--step", help="A plan step the session works on, added to the ones on record.")
    focus_verb.add_argument("--related-plan", dest="related_plan",
                            help="Another plan the session also does work for, added to the ones on record.")
    set_verb.add_argument("--harness")
    set_verb.add_argument("--launch-cwd", dest="launchCwd",
                          help="Where the session was launched from, which a resume launches in again.")
    set_verb.add_argument("--handed-off", dest="handed_off", action="store_true",
                          help="Mark the session as having handed its work on to a later one (now).")
    focus_verb.add_argument("--continued-from", dest="continuedFrom")
    focus_verb.add_argument("--replace", action="store_true")
    args = parser.parse_args(argv)
    if getattr(args, "legacy_dirs", None):
        global LEGACY_DIRS
        LEGACY_DIRS = [Path(d) for d in args.legacy_dirs]

    try:
        if args.verb == "dir":
            print(default_dir())
        elif args.verb == "get":
            print(json.dumps(read(args.session_id, args.record_dir)))
        elif args.verb == "lifecycle":
            for sid in set_lifecycle(args.targets, args.state, args.record_dir):
                print(f"{args.state}: {sid}")
        elif args.verb == "focus":
            note = focus(args.session_id, plan_file=args.planFile, workstream_id=args.workstreamId,
                         continued_from=args.continuedFrom, step=args.step, related_plan=args.related_plan,
                         replace=args.replace,
                         record_dir=args.record_dir)
            if note:
                print(note)
        else:
            changes = {f: getattr(args, f, None) for f in FIELDS if getattr(args, f, None) is not None}
            if args.handed_off:
                changes["handedOff"] = datetime.now(timezone.utc).isoformat(timespec="seconds")
            update(args.session_id, changes, args.record_dir, add_steps=[args.step] if args.step else [])
    except ValueError as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
