import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

import pytest

import sessionRecord

_SID = "3f2a1b9c-4d5e-6f70-8912-abcdef012345"
_CLI = str(Path(sessionRecord.__file__))


def _json(d: Path, sid: str = _SID) -> dict:
    return json.loads((d / f"{sid}.json").read_text(encoding="utf-8"))


class TestUpdateAndRead:
    def test_writes_a_json_record_with_the_given_fields(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "myproj-123", "planFile": "C:/plans/p.md"}, tmp_path)

        assert _json(tmp_path) == {"workstreamId": "myproj-123", "planFile": "C:/plans/p.md"}
        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "myproj-123", "planFile": "C:/plans/p.md"}

    def test_each_field_is_written_independently(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w"}, tmp_path)
        sessionRecord.update(_SID, {"harness": "pi"}, tmp_path)
        sessionRecord.update(_SID, {"planFile": "p.md"}, tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "w", "harness": "pi", "planFile": "p.md"}

    def test_overwrites_a_field(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)
        sessionRecord.update(_SID, {"workstreamId": "second"}, tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "second"}

    def test_an_empty_value_removes_the_field(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w", "harness": "pi"}, tmp_path)
        sessionRecord.update(_SID, {"workstreamId": ""}, tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "pi"}

    def test_an_emptied_record_is_deleted(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w"}, tmp_path)
        sessionRecord.update(_SID, {"workstreamId": ""}, tmp_path)

        assert list(tmp_path.iterdir()) == []

    def test_creates_the_dir(self, tmp_path):
        d = tmp_path / "new" / "dir"
        sessionRecord.update(_SID, {"workstreamId": "w"}, d)

        assert sessionRecord.read(_SID, d) == {"workstreamId": "w"}

    def test_leaves_no_temp_file_behind(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w"}, tmp_path)

        assert [p.name for p in tmp_path.iterdir()] == [f"{_SID}.json"]

    def test_a_failed_replace_keeps_the_old_record_and_removes_the_temp_file(self, tmp_path, monkeypatch):
        sessionRecord.update(_SID, {"workstreamId": "old"}, tmp_path)

        def deny(*_):
            raise PermissionError("in use")
        monkeypatch.setattr(sessionRecord.os, "replace", deny)
        with pytest.raises(PermissionError):
            sessionRecord.update(_SID, {"workstreamId": "new"}, tmp_path)

        assert [p.name for p in tmp_path.iterdir()] == [f"{_SID}.json"]
        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "old"}

    def test_rejects_an_unknown_field(self, tmp_path):
        with pytest.raises(ValueError, match="Unknown field"):
            sessionRecord.update(_SID, {"color": "red"}, tmp_path)

    def test_read_is_empty_when_the_session_has_no_record(self, tmp_path):
        assert sessionRecord.read(_SID, tmp_path) == {}

    @pytest.mark.parametrize("sid", ["../x", "a b", "", "x.y"])
    def test_rejects_a_session_id_that_could_escape_the_dir(self, tmp_path, sid):
        with pytest.raises(ValueError, match="Invalid session id"):
            sessionRecord.update(sid, {"workstreamId": "w"}, tmp_path)
        with pytest.raises(ValueError, match="Invalid session id"):
            sessionRecord.read(sid, tmp_path)

    def test_defaults_to_the_default_dir(self, tmp_path, monkeypatch):
        monkeypatch.setattr(sessionRecord, "_DEFAULT_DIR", tmp_path)
        sessionRecord.update(_SID, {"workstreamId": "w"})

        assert sessionRecord.read(_SID) == {"workstreamId": "w"}
        assert (tmp_path / f"{_SID}.json").exists()


class TestMigrationFromTxt:
    def test_read_takes_the_workstream_id_from_a_legacy_txt(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("myproj-1\r\nignored", encoding="utf-8")

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "myproj-1"}

    def test_update_carries_the_txt_id_into_json_and_deletes_the_txt(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("myproj-1", encoding="utf-8")

        sessionRecord.update(_SID, {"harness": "copilot"}, tmp_path)

        assert _json(tmp_path) == {"workstreamId": "myproj-1", "harness": "copilot"}
        assert not (tmp_path / f"{_SID}.txt").exists()

    def test_json_wins_over_a_txt(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("old", encoding="utf-8")
        (tmp_path / f"{_SID}.json").write_text('{"workstreamId": "new"}', encoding="utf-8")

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "new"}

    def test_clearing_the_last_field_deletes_the_txt_too(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("old", encoding="utf-8")

        sessionRecord.update(_SID, {"workstreamId": ""}, tmp_path)

        assert list(tmp_path.iterdir()) == []


class TestWorkstreamIdDisplay:
    def test_returns_the_id_recorded_for_the_session(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "myproj-123"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "myproj-123"

    def test_reads_a_legacy_txt(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("myproj-123", encoding="utf-8")
        assert sessionRecord.workstream_id(_SID, tmp_path) == "myproj-123"

    def test_empty_when_the_session_has_none(self, tmp_path):
        sessionRecord.update("other-session", {"workstreamId": "myproj-123"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == ""

    def test_empty_when_the_record_has_no_workstream_id(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "pi"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == ""

    def test_empty_without_a_session_id(self, tmp_path):
        assert sessionRecord.workstream_id(None, tmp_path) == ""

    def test_empty_for_a_session_id_that_could_escape_the_dir(self, tmp_path):
        (tmp_path / "x.json").write_text('{"workstreamId": "outside"}', encoding="utf-8")
        sub = tmp_path / "sub"
        sub.mkdir()
        assert sessionRecord.workstream_id("../x", sub) == ""

    @pytest.mark.parametrize("content", ["{not json", "[1, 2]", '{"workstreamId": 7}'])
    def test_empty_for_a_malformed_record(self, tmp_path, content):
        (tmp_path / f"{_SID}.json").write_text(content, encoding="utf-8")
        assert sessionRecord.workstream_id(_SID, tmp_path) == ""

    def test_first_line_only_with_control_characters_stripped(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "a\x1b[31mb\tc\r\nsecond line"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "a[31mbc"

    def test_truncates_long_ids(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "x" * 60}, tmp_path)
        out = sessionRecord.workstream_id(_SID, tmp_path)
        assert len(out) == 40 and out.endswith("...")

    def test_picks_up_a_changed_id(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "first"
        sessionRecord.update(_SID, {"workstreamId": "second-id"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "second-id"

    def test_serves_an_unchanged_file_from_the_cache(self, tmp_path, monkeypatch):
        sessionRecord.update(_SID, {"workstreamId": "cached"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "cached"
        monkeypatch.setattr(Path, "read_text", lambda *a, **k: pytest.fail("re-read an unchanged record"))

        assert sessionRecord.workstream_id(_SID, tmp_path) == "cached"


class TestPlanFile:
    def test_returns_the_plan_recorded_for_the_session(self, tmp_path):
        sessionRecord.update(_SID, {"planFile": "C:/plans/myplan.md"}, tmp_path)
        assert sessionRecord.plan_file(_SID, tmp_path) == "C:/plans/myplan.md"

    def test_empty_when_the_record_has_no_plan(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "myproj-123"}, tmp_path)
        assert sessionRecord.plan_file(_SID, tmp_path) == ""

    def test_empty_when_the_session_has_no_record(self, tmp_path):
        assert sessionRecord.plan_file(_SID, tmp_path) == ""

    def test_empty_without_a_valid_session_id(self, tmp_path):
        assert sessionRecord.plan_file(None, tmp_path) == ""
        assert sessionRecord.plan_file("../x", tmp_path) == ""

    @pytest.mark.parametrize("content", ["{not json", "[1, 2]", '{"planFile": 7}'])
    def test_empty_for_a_malformed_record(self, tmp_path, content):
        (tmp_path / f"{_SID}.json").write_text(content, encoding="utf-8")
        assert sessionRecord.plan_file(_SID, tmp_path) == ""

    def test_picks_up_a_changed_plan(self, tmp_path):
        sessionRecord.update(_SID, {"planFile": "a.md"}, tmp_path)
        assert sessionRecord.plan_file(_SID, tmp_path) == "a.md"
        sessionRecord.update(_SID, {"planFile": "bb.md"}, tmp_path)
        assert sessionRecord.plan_file(_SID, tmp_path) == "bb.md"

    def test_shares_the_cache_with_workstream_id(self, tmp_path, monkeypatch):
        sessionRecord.update(_SID, {"planFile": "a.md", "workstreamId": "ws"}, tmp_path)
        assert sessionRecord.workstream_id(_SID, tmp_path) == "ws"
        monkeypatch.setattr(Path, "read_text", lambda *a, **k: pytest.fail("re-read an unchanged record"))

        assert sessionRecord.plan_file(_SID, tmp_path) == "a.md"


class TestFocus:
    def _plan(self, tmp_path, name="plan.md"):
        p = tmp_path / "plans" / name
        p.parent.mkdir(exist_ok=True)
        p.write_text("# plan", encoding="utf-8")
        return p

    def test_sets_plan_and_workstream_id(self, tmp_path):
        plan = self._plan(tmp_path)
        sessionRecord.focus(_SID, plan_file=str(plan), workstream_id="12345", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": plan.resolve().as_posix(), "workstreamId": "12345"}

    def test_leaves_other_fields_alone(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "pi", "workstreamId": "w"}, tmp_path)
        plan = self._plan(tmp_path)
        sessionRecord.focus(_SID, plan_file=str(plan), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "pi", "workstreamId": "w",
                                                      "planFile": plan.resolve().as_posix()}

    def test_stores_a_relative_plan_as_its_absolute_real_path_with_slashes(self, tmp_path, monkeypatch):
        plan = self._plan(tmp_path)
        monkeypatch.chdir(tmp_path)
        sessionRecord.focus(_SID, plan_file="plans/plan.md", record_dir=tmp_path / "rec")

        stored = sessionRecord.read(_SID, tmp_path / "rec")["planFile"]
        assert stored == os.path.realpath(plan).replace("\\", "/")
        assert "\\" not in stored

    def test_rejects_a_plan_that_does_not_exist(self, tmp_path):
        with pytest.raises(ValueError, match="No such plan file"):
            sessionRecord.focus(_SID, plan_file=str(tmp_path / "missing.md"), record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_the_same_plan_again_is_a_no_op_even_in_another_spelling(self, tmp_path):
        plan = self._plan(tmp_path)
        # pl seeds the record through `set`, in its own spelling of the path.
        sessionRecord.update(_SID, {"planFile": str(plan).upper()}, tmp_path)

        sessionRecord.focus(_SID, plan_file=str(plan), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": str(plan).upper()}

    def test_the_same_workstream_id_again_is_a_no_op(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w"}, tmp_path)
        sessionRecord.focus(_SID, workstream_id="w", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "w"}

    def test_refuses_to_change_a_held_plan_and_writes_nothing(self, tmp_path):
        a, b = self._plan(tmp_path, "a.md"), self._plan(tmp_path, "b.md")
        sessionRecord.focus(_SID, plan_file=str(a), record_dir=tmp_path)

        with pytest.raises(ValueError, match=r"planFile.*a\.md.*b\.md.*--replace"):
            sessionRecord.focus(_SID, plan_file=str(b), workstream_id="w", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": a.resolve().as_posix()}

    def test_refuses_to_change_a_held_workstream_id(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)

        with pytest.raises(ValueError, match="workstreamId.*first.*second"):
            sessionRecord.focus(_SID, workstream_id="second", record_dir=tmp_path)

    def test_refuses_to_clear_a_held_field(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)

        with pytest.raises(ValueError, match="workstreamId"):
            sessionRecord.focus(_SID, workstream_id="", record_dir=tmp_path)

    def test_clearing_an_absent_field_is_a_no_op(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "pi"}, tmp_path)
        sessionRecord.focus(_SID, workstream_id="", plan_file="", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "pi"}

    def test_replace_changes_and_clears_held_fields(self, tmp_path):
        a, b = self._plan(tmp_path, "a.md"), self._plan(tmp_path, "b.md")
        sessionRecord.focus(_SID, plan_file=str(a), workstream_id="first", record_dir=tmp_path)

        sessionRecord.focus(_SID, plan_file=str(b), workstream_id="", replace=True, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": b.resolve().as_posix()}


class TestSteps:
    def test_add_steps_appends_the_step_labels(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "pi"}, tmp_path, add_steps=["Step 5.2: Which steps"])
        sessionRecord.update(_SID, {}, tmp_path, add_steps=["Step 6"])

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "pi", "steps": ["Step 5.2", "Step 6"]}

    def test_a_step_already_listed_is_not_added_again_in_any_spelling(self, tmp_path):
        sessionRecord.update(_SID, {}, tmp_path, add_steps=["Step 3: old title"])
        sessionRecord.update(_SID, {}, tmp_path, add_steps=["step  3", "Step 3: renamed"])

        assert sessionRecord.read(_SID, tmp_path) == {"steps": ["Step 3"]}

    def test_a_ref_that_isnt_a_step_heading_is_kept_whole_and_trimmed(self, tmp_path):
        sessionRecord.update(_SID, {}, tmp_path, add_steps=["  Later  "])

        assert sessionRecord.read(_SID, tmp_path) == {"steps": ["Later"]}

    def test_an_empty_step_is_ignored(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "pi"}, tmp_path, add_steps=["", "  "])

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "pi"}

    def test_focus_adds_a_step_without_refusing_another(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "w"}, tmp_path, add_steps=["Step 1"])

        sessionRecord.focus(_SID, step="Step 2: next", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "w", "steps": ["Step 1", "Step 2"]}

    def test_focus_writes_no_step_when_it_refuses(self, tmp_path):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)

        with pytest.raises(ValueError):
            sessionRecord.focus(_SID, workstream_id="second", step="Step 2", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "first"}

    def test_a_legacy_txt_record_gains_steps_and_moves_to_json(self, tmp_path):
        (tmp_path / f"{_SID}.txt").write_text("ws", encoding="utf-8")

        sessionRecord.update(_SID, {}, tmp_path, add_steps=["Step 1"])

        assert _json(tmp_path) == {"workstreamId": "ws", "steps": ["Step 1"]}
        assert not (tmp_path / f"{_SID}.txt").exists()


class TestRelatedPlans:
    def _plan(self, tmp_path, name):
        p = tmp_path / "plans" / name
        p.parent.mkdir(exist_ok=True)
        p.write_text("# plan", encoding="utf-8")
        return p

    def test_adds_related_plans_as_real_paths_beside_the_held_plan(self, tmp_path):
        a, b, c = (self._plan(tmp_path, n) for n in ("a.md", "b.md", "c.md"))
        sessionRecord.focus(_SID, plan_file=str(a), record_dir=tmp_path)

        sessionRecord.focus(_SID, related_plan=str(b), record_dir=tmp_path)
        sessionRecord.focus(_SID, related_plan=str(c), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": a.resolve().as_posix(),
                                                      "relatedPlans": [b.resolve().as_posix(), c.resolve().as_posix()]}

    def test_a_plan_already_listed_or_held_is_not_added_again_in_any_spelling(self, tmp_path):
        a, b = self._plan(tmp_path, "a.md"), self._plan(tmp_path, "b.md")
        sessionRecord.focus(_SID, plan_file=str(a), related_plan=str(b), record_dir=tmp_path)

        sessionRecord.focus(_SID, related_plan=str(b).upper(), record_dir=tmp_path)
        sessionRecord.focus(_SID, related_plan=str(a).upper(), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": a.resolve().as_posix(),
                                                      "relatedPlans": [b.resolve().as_posix()]}

    def test_is_not_refused_when_a_plan_is_held(self, tmp_path):
        a, b = self._plan(tmp_path, "a.md"), self._plan(tmp_path, "b.md")
        sessionRecord.update(_SID, {"planFile": str(a), "workstreamId": "w"}, tmp_path)

        sessionRecord.focus(_SID, related_plan=str(b), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path)["relatedPlans"] == [b.resolve().as_posix()]

    def test_rejects_a_related_plan_that_does_not_exist(self, tmp_path):
        with pytest.raises(ValueError, match="No such plan file"):
            sessionRecord.focus(_SID, related_plan=str(tmp_path / "missing.md"), record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_writes_no_related_plan_when_focus_refuses(self, tmp_path):
        b = self._plan(tmp_path, "b.md")
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)

        with pytest.raises(ValueError):
            sessionRecord.focus(_SID, workstream_id="second", related_plan=str(b), record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "first"}

    def test_cli_focus_adds_a_related_plan(self, tmp_path):
        b = self._plan(tmp_path, "b.md")

        assert sessionRecord.main(["focus", _SID, f"--related-plan={b}", "--dir", str(tmp_path / "rec")]) == 0

        assert sessionRecord.read(_SID, tmp_path / "rec") == {"relatedPlans": [b.resolve().as_posix()]}


_PRED = "8588fa14-b2b7-462c-a6dc-fa6374f2a48a"


class TestFocusContinuedFrom:
    def test_copies_the_predecessors_plan_and_workstream_id_and_records_the_link(self, tmp_path):
        sessionRecord.update(_PRED, {"planFile": "C:/plans/p.md", "workstreamId": "ws", "harness": "pi"}, tmp_path)
        sessionRecord.update(_SID, {"harness": "claude"}, tmp_path)

        note = sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert note == ""
        assert sessionRecord.read(_SID, tmp_path) == {"harness": "claude", "planFile": "C:/plans/p.md",
                                                      "workstreamId": "ws", "continuedFrom": _PRED}
        assert sessionRecord.read(_PRED, tmp_path)["harness"] == "pi"

    def test_resolves_a_unique_prefix(self, tmp_path):
        sessionRecord.update(_PRED, {"workstreamId": "ws"}, tmp_path)
        sessionRecord.update("0000aaaa-other", {"workstreamId": "x"}, tmp_path)

        sessionRecord.focus(_SID, continued_from="8588", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "ws", "continuedFrom": _PRED}

    def test_resolves_a_legacy_txt_record(self, tmp_path):
        (tmp_path / f"{_PRED}.txt").write_text("ws-old", encoding="utf-8")

        sessionRecord.focus(_SID, continued_from="8588fa14", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "ws-old", "continuedFrom": _PRED}

    def test_an_ambiguous_prefix_raises_naming_the_candidates(self, tmp_path):
        sessionRecord.update("8588aaaa", {"workstreamId": "a"}, tmp_path)
        sessionRecord.update("8588bbbb", {"workstreamId": "b"}, tmp_path)

        with pytest.raises(ValueError, match="8588aaaa.*8588bbbb"):
            sessionRecord.focus(_SID, continued_from="8588", record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_an_exact_id_wins_over_longer_ids_it_prefixes(self, tmp_path):
        sessionRecord.update("8588", {"workstreamId": "exact"}, tmp_path)
        sessionRecord.update("8588bbbb", {"workstreamId": "longer"}, tmp_path)

        sessionRecord.focus(_SID, continued_from="8588", record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path)["workstreamId"] == "exact"

    def test_the_session_itself_is_no_candidate(self, tmp_path):
        current = "8588ffff-0000-0000-0000-000000000000"
        sessionRecord.update(current, {"harness": "pi"}, tmp_path)
        sessionRecord.update(_PRED, {"workstreamId": "ws"}, tmp_path)

        sessionRecord.focus(current, continued_from="8588", record_dir=tmp_path)

        assert sessionRecord.read(current, tmp_path)["continuedFrom"] == _PRED

    def test_a_session_naming_itself_raises(self, tmp_path):
        with pytest.raises(ValueError, match="itself"):
            sessionRecord.focus(_SID, continued_from=_SID, record_dir=tmp_path)

    def test_a_full_uuid_with_no_record_records_just_the_link_and_says_so(self, tmp_path):
        note = sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"continuedFrom": _PRED}
        assert _PRED in note and "only the link" in note

    def test_a_predecessor_with_no_plan_or_id_on_record_gets_the_note_too(self, tmp_path):
        sessionRecord.update(_PRED, {"harness": "pi"}, tmp_path)

        note = sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"continuedFrom": _PRED}
        assert "only the link" in note

    def test_an_unmatched_prefix_raises_asking_for_the_full_id(self, tmp_path):
        with pytest.raises(ValueError, match="8588fa14.*full"):
            sessionRecord.focus(_SID, continued_from="8588fa14", record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_rejects_a_reference_that_could_escape_the_dir(self, tmp_path):
        with pytest.raises(ValueError, match="Invalid session id"):
            sessionRecord.focus(_SID, continued_from="../x", record_dir=tmp_path)

    def test_an_explicit_plan_wins_over_the_predecessors(self, tmp_path):
        plan = tmp_path / "mine.md"
        plan.write_text("# p", encoding="utf-8")
        sessionRecord.update(_PRED, {"planFile": "C:/plans/theirs.md", "workstreamId": "ws"}, tmp_path)

        sessionRecord.focus(_SID, plan_file=str(plan), continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": plan.resolve().as_posix(), "workstreamId": "ws",
                                                      "continuedFrom": _PRED}

    def test_an_explicit_workstream_id_wins_over_the_predecessors(self, tmp_path):
        sessionRecord.update(_PRED, {"planFile": "C:/plans/theirs.md", "workstreamId": "theirs"}, tmp_path)

        sessionRecord.focus(_SID, workstream_id="mine", continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": "C:/plans/theirs.md", "workstreamId": "mine",
                                                      "continuedFrom": _PRED}

    def test_a_copied_plan_that_no_longer_exists_is_copied_anyway(self, tmp_path):
        gone = (tmp_path / "gone.md").as_posix()
        sessionRecord.update(_PRED, {"planFile": gone}, tmp_path)

        sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path)["planFile"] == gone

    def test_a_conflicting_held_plan_refuses_and_writes_nothing(self, tmp_path):
        a = tmp_path / "a.md"
        a.write_text("# a", encoding="utf-8")
        sessionRecord.focus(_SID, plan_file=str(a), record_dir=tmp_path)
        sessionRecord.update(_PRED, {"planFile": "C:/plans/other.md", "workstreamId": "ws"}, tmp_path)

        with pytest.raises(ValueError, match="planFile.*--replace"):
            sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": a.resolve().as_posix()}

    def test_the_same_held_plan_is_a_no_op(self, tmp_path):
        a = tmp_path / "a.md"
        a.write_text("# a", encoding="utf-8")
        sessionRecord.focus(_SID, plan_file=str(a), record_dir=tmp_path)
        sessionRecord.update(_PRED, {"planFile": str(a).upper()}, tmp_path)

        sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {"planFile": a.resolve().as_posix(), "continuedFrom": _PRED}

    def test_changing_the_link_needs_replace_and_empty_clears_it(self, tmp_path):
        other = "0000aaaa-0000-0000-0000-000000000000"
        sessionRecord.focus(_SID, continued_from=_PRED, record_dir=tmp_path)

        with pytest.raises(ValueError, match="continuedFrom"):
            sessionRecord.focus(_SID, continued_from=other, record_dir=tmp_path)
        sessionRecord.focus(_SID, continued_from=other, replace=True, record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {"continuedFrom": other}

        sessionRecord.focus(_SID, continued_from="", replace=True, record_dir=tmp_path)
        assert sessionRecord.read(_SID, tmp_path) == {}


def test_default_dir_is_this_repos_auto_sessionWorkstreams():
    repo_root = Path(sessionRecord.__file__).parents[3]
    assert sessionRecord.default_dir() == repo_root / "auto" / "sessionWorkstreams"


class TestLegacyDirs:
    """Records a caller names in LEGACY_DIRS are read when the session has none in the record dir; writes go only
    to the record dir."""

    @pytest.fixture
    def dirs(self, tmp_path, monkeypatch):
        current, legacy = tmp_path / "current", tmp_path / "legacy"
        legacy.mkdir()
        monkeypatch.setattr(sessionRecord, "LEGACY_DIRS", [legacy])
        return current, legacy

    @pytest.mark.parametrize("name, content, expected", [
        (f"{_SID}.json", '{"workstreamId": "ws", "planFile": "C:/plans/p.md"}',
         {"workstreamId": "ws", "planFile": "C:/plans/p.md"}),
        (f"{_SID}.txt", "ws-old", {"workstreamId": "ws-old"}),
    ])
    def test_read_falls_back_to_a_legacy_record(self, dirs, name, content, expected):
        current, legacy = dirs
        (legacy / name).write_text(content, encoding="utf-8")

        assert sessionRecord.read(_SID, current) == expected

    def test_a_record_in_the_record_dir_wins(self, dirs):
        current, legacy = dirs
        (legacy / f"{_SID}.json").write_text('{"workstreamId": "old"}', encoding="utf-8")
        sessionRecord.update(_SID, {"workstreamId": "new"}, current)

        assert sessionRecord.read(_SID, current) == {"workstreamId": "new"}
        assert sessionRecord.workstream_id(_SID, current) == "new"

    def test_plan_file_and_workstream_id_read_a_legacy_record(self, dirs):
        current, legacy = dirs
        (legacy / f"{_SID}.json").write_text('{"workstreamId": "ws", "planFile": "C:/plans/p.md"}', encoding="utf-8")

        assert sessionRecord.plan_file(_SID, current) == "C:/plans/p.md"
        assert sessionRecord.workstream_id(_SID, current) == "ws"

    def test_update_writes_the_merged_record_to_the_record_dir_and_leaves_the_legacy_one(self, dirs):
        current, legacy = dirs
        legacy_text = '{"planFile": "C:/plans/p.md"}'
        (legacy / f"{_SID}.json").write_text(legacy_text, encoding="utf-8")

        sessionRecord.update(_SID, {"workstreamId": "ws"}, current)

        assert _json(current) == {"planFile": "C:/plans/p.md", "workstreamId": "ws"}
        assert (legacy / f"{_SID}.json").read_text(encoding="utf-8") == legacy_text

    def test_continued_from_resolves_a_prefix_found_in_a_legacy_dir(self, dirs):
        current, legacy = dirs
        (legacy / f"{_PRED}.json").write_text('{"workstreamId": "ws"}', encoding="utf-8")

        sessionRecord.focus(_SID, continued_from="8588", record_dir=current)

        assert _json(current) == {"workstreamId": "ws", "continuedFrom": _PRED}

    def test_the_cli_takes_legacy_dirs(self, tmp_path, monkeypatch, capsys):
        monkeypatch.setattr(sessionRecord, "LEGACY_DIRS", [])
        legacy = tmp_path / "legacy"
        legacy.mkdir()
        (legacy / f"{_SID}.json").write_text('{"workstreamId": "ws"}', encoding="utf-8")

        assert sessionRecord.main(["get", _SID, "--dir", str(tmp_path / "current"), f"--legacy-dir={legacy}"]) == 0

        assert json.loads(capsys.readouterr().out) == {"workstreamId": "ws"}

    def test_none_by_default(self):
        assert sessionRecord.LEGACY_DIRS == []


class TestCli:
    def _run(self, *args):
        return subprocess.run([sys.executable, _CLI, *args], capture_output=True, text=True)

    def test_set_then_get(self, tmp_path):
        r = self._run("set", _SID, "--workstream-id=w1", "--plan-file=C:/p.md", "--harness=claude", "--dir", str(tmp_path))
        assert r.returncode == 0, r.stderr

        r = self._run("get", _SID, "--dir", str(tmp_path))
        assert json.loads(r.stdout) == {"workstreamId": "w1", "planFile": "C:/p.md", "harness": "claude"}

    def test_set_with_an_empty_value_clears_the_field(self, tmp_path):
        self._run("set", _SID, "--workstream-id=w1", "--harness=claude", "--dir", str(tmp_path))
        self._run("set", _SID, "--workstream-id=", "--dir", str(tmp_path))

        assert sessionRecord.read(_SID, tmp_path) == {"harness": "claude"}

    def test_get_prints_an_empty_object_for_no_record(self, tmp_path):
        r = self._run("get", _SID, "--dir", str(tmp_path))
        assert r.returncode == 0 and json.loads(r.stdout) == {}

    def test_invalid_session_id_fails_with_a_message(self, tmp_path):
        r = self._run("set", "..\\evil", "--workstream-id=w", "--dir", str(tmp_path))
        assert r.returncode == 1
        assert "Invalid session id" in r.stderr
        assert list(tmp_path.iterdir()) == []

    def test_dir_prints_the_default_dir(self):
        r = self._run("dir")
        assert r.stdout.strip() == str(sessionRecord.default_dir())

    def test_main_in_process(self, tmp_path, capsys):
        # The subprocess tests above don't register with coverage; this one does.
        assert sessionRecord.main(["set", _SID, "--workstream-id=w", "--dir", str(tmp_path)]) == 0
        assert sessionRecord.main(["get", _SID, "--dir", str(tmp_path)]) == 0
        assert json.loads(capsys.readouterr().out) == {"workstreamId": "w"}
        assert sessionRecord.main(["set", "a b", "--harness=x", "--dir", str(tmp_path)]) == 1
        assert sessionRecord.main(["dir"]) == 0
    def test_focus_sets_fields(self, tmp_path):
        plan = tmp_path / "p.md"
        plan.write_text("# p", encoding="utf-8")
        r = self._run("focus", _SID, f"--plan-file={plan}", "--workstream-id=12345", "--dir", str(tmp_path / "rec"))
        assert r.returncode == 0, r.stderr

        assert sessionRecord.read(_SID, tmp_path / "rec") == {"planFile": plan.resolve().as_posix(), "workstreamId": "12345"}

    def test_focus_conflict_fails_with_a_message_and_replace_overrides(self, tmp_path, capsys):
        sessionRecord.update(_SID, {"workstreamId": "first"}, tmp_path)

        assert sessionRecord.main(["focus", _SID, "--workstream-id=second", "--dir", str(tmp_path)]) == 1
        assert "--replace" in capsys.readouterr().err
        assert sessionRecord.main(["focus", _SID, "--workstream-id=second", "--replace", "--dir", str(tmp_path)]) == 0
        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "second"}
    def test_focus_continued_from_copies_and_is_silent(self, tmp_path, capsys):
        sessionRecord.update(_PRED, {"workstreamId": "ws"}, tmp_path)

        assert sessionRecord.main(["focus", _SID, "--continued-from=8588", "--dir", str(tmp_path)]) == 0

        assert capsys.readouterr().out == ""
        assert sessionRecord.read(_SID, tmp_path) == {"workstreamId": "ws", "continuedFrom": _PRED}

    def test_focus_continued_from_prints_the_note_when_nothing_was_copied(self, tmp_path, capsys):
        assert sessionRecord.main(["focus", _SID, f"--continued-from={_PRED}", "--dir", str(tmp_path)]) == 0

        assert "only the link" in capsys.readouterr().out
    def test_set_adds_a_step_and_marks_handed_off(self, tmp_path):
        assert sessionRecord.main(["set", _SID, "--harness=pi", "--step=Step 4: x", "--dir", str(tmp_path)]) == 0
        assert sessionRecord.main(["set", _SID, "--handed-off", "--dir", str(tmp_path)]) == 0

        record = sessionRecord.read(_SID, tmp_path)
        assert record["harness"] == "pi" and record["steps"] == ["Step 4"]
        handed_off = datetime.fromisoformat(record["handedOff"])
        assert handed_off.tzinfo is not None
        assert abs((datetime.now(timezone.utc) - handed_off).total_seconds()) < 60

    def test_focus_adds_a_step(self, tmp_path):
        assert sessionRecord.main(["focus", _SID, "--step=Step 7", "--dir", str(tmp_path)]) == 0

        assert sessionRecord.read(_SID, tmp_path) == {"steps": ["Step 7"]}


    def test_set_records_the_launch_cwd(self, tmp_path):
        assert sessionRecord.main(["set", _SID, f"--launch-cwd={tmp_path}", "--dir", str(tmp_path / "rec")]) == 0

        assert sessionRecord.read(_SID, tmp_path / "rec") == {"launchCwd": tmp_path.resolve().as_posix()}


class TestLaunchCwd:
    def test_is_stored_as_its_absolute_real_path_with_slashes(self, tmp_path, monkeypatch):
        (tmp_path / "repo").mkdir()
        monkeypatch.chdir(tmp_path)

        sessionRecord.update(_SID, {"launchCwd": "repo\\sub\\.."}, tmp_path / "rec")

        assert sessionRecord.read(_SID, tmp_path / "rec")["launchCwd"] == (tmp_path / "repo").resolve().as_posix()

    @pytest.mark.skipif(sys.platform != "win32", reason="the sandbox account's junctions are a Windows hazard")
    def test_a_path_through_a_junction_is_stored_as_the_junctions_target(self, tmp_path):
        import _winapi
        (tmp_path / "real").mkdir()
        _winapi.CreateJunction(str(tmp_path / "real"), str(tmp_path / "link"))

        sessionRecord.update(_SID, {"launchCwd": str(tmp_path / "link")}, tmp_path / "rec")

        assert sessionRecord.read(_SID, tmp_path / "rec")["launchCwd"] == (tmp_path / "real").resolve().as_posix()

    def test_an_empty_value_still_clears_it(self, tmp_path):
        sessionRecord.update(_SID, {"launchCwd": str(tmp_path), "harness": "pi"}, tmp_path / "rec")
        sessionRecord.update(_SID, {"launchCwd": ""}, tmp_path / "rec")

        assert sessionRecord.read(_SID, tmp_path / "rec") == {"harness": "pi"}


class TestReadAll:
    def test_returns_every_json_record_by_session_id(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "claude"}, tmp_path)
        sessionRecord.update(_PRED, {"workstreamId": "ws"}, tmp_path)

        assert sessionRecord.read_all(tmp_path) == {_SID: {"harness": "claude"}, _PRED: {"workstreamId": "ws"}}

    def test_skips_unreadable_records_legacy_txt_and_bad_names(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "claude"}, tmp_path)
        (tmp_path / f"{_PRED}.json").write_text("{", encoding="utf-8")
        (tmp_path / "list.json").write_text("[]", encoding="utf-8")
        (tmp_path / "a b.json").write_text("{}", encoding="utf-8")
        (tmp_path / "old.txt").write_text("ws", encoding="utf-8")

        assert sessionRecord.read_all(tmp_path) == {_SID: {"harness": "claude"}}

    def test_the_record_dir_wins_over_a_legacy_dir(self, tmp_path, monkeypatch):
        current, legacy = tmp_path / "current", tmp_path / "legacy"
        legacy.mkdir()
        monkeypatch.setattr(sessionRecord, "LEGACY_DIRS", [legacy])
        (legacy / f"{_SID}.json").write_text('{"workstreamId": "old"}', encoding="utf-8")
        (legacy / f"{_PRED}.json").write_text('{"workstreamId": "pred"}', encoding="utf-8")
        sessionRecord.update(_SID, {"workstreamId": "new"}, current)

        assert sessionRecord.read_all(current) == {_SID: {"workstreamId": "new"}, _PRED: {"workstreamId": "pred"}}

    def test_empty_when_the_dir_is_missing(self, tmp_path):
        assert sessionRecord.read_all(tmp_path / "none") == {}


class TestLifecycle:
    def _plan(self, tmp_path, name="plan.md"):
        path = tmp_path / name
        path.write_text("# plan", encoding="utf-8")
        return str(path)

    def test_update_takes_each_lifecycle_state_and_empty_clears_it(self, tmp_path):
        for state in ("open", "paused", "temp", "archived"):
            sessionRecord.update(_SID, {"lifecycle": state, "harness": "claude"}, tmp_path)
            assert _json(tmp_path)["lifecycle"] == state

        sessionRecord.update(_SID, {"lifecycle": ""}, tmp_path)

        assert _json(tmp_path) == {"harness": "claude"}

    def test_update_refuses_another_lifecycle_value_and_writes_nothing(self, tmp_path):
        with pytest.raises(ValueError, match="bogus"):
            sessionRecord.update(_SID, {"lifecycle": "bogus", "harness": "claude"}, tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_sets_the_state_of_sessions_named_by_id_keeping_their_other_fields(self, tmp_path):
        sessionRecord.update(_SID, {"harness": "claude", "lifecycle": "open"}, tmp_path)

        changed = sessionRecord.set_lifecycle([_SID, _PRED], "archived", tmp_path)

        assert changed == [_SID, _PRED]
        assert _json(tmp_path) == {"harness": "claude", "lifecycle": "archived"}
        assert _json(tmp_path, _PRED) == {"lifecycle": "archived"}

    def test_resolves_a_unique_prefix_of_a_recorded_session(self, tmp_path):
        sessionRecord.update(_PRED, {"harness": "claude"}, tmp_path)

        assert sessionRecord.set_lifecycle(["8588"], "paused", tmp_path) == [_PRED]
        assert _json(tmp_path, _PRED)["lifecycle"] == "paused"

    def test_an_unmatched_prefix_raises(self, tmp_path):
        with pytest.raises(ValueError, match="No session record matches '8588'"):
            sessionRecord.set_lifecycle(["8588"], "paused", tmp_path)

    def test_a_plan_names_every_session_whose_record_has_it_as_its_plan(self, tmp_path):
        plan, other = self._plan(tmp_path), self._plan(tmp_path, "other.md")
        records = tmp_path / "rec"
        sessionRecord.focus(_SID, plan_file=plan, record_dir=records)
        sessionRecord.focus(_PRED, plan_file=plan.upper(), record_dir=records)
        sessionRecord.focus("third", plan_file=other, record_dir=records)
        sessionRecord.focus("fourth", related_plan=plan, record_dir=records)

        changed = sessionRecord.set_lifecycle([plan], "archived", records)

        assert sorted(changed) == sorted([_SID, _PRED])
        assert {sid: r.get("lifecycle") for sid, r in sessionRecord.read_all(records).items()} == {
            _SID: "archived", _PRED: "archived", "third": None, "fourth": None}

    def test_a_plan_no_record_names_raises(self, tmp_path):
        with pytest.raises(ValueError, match="No session record names plan"):
            sessionRecord.set_lifecycle([self._plan(tmp_path)], "archived", tmp_path / "rec")

    def test_a_session_named_twice_is_changed_once(self, tmp_path):
        plan = self._plan(tmp_path)
        sessionRecord.focus(_SID, plan_file=plan, record_dir=tmp_path / "rec")

        assert sessionRecord.set_lifecycle([_SID, plan], "temp", tmp_path / "rec") == [_SID]

    def test_one_bad_target_writes_nothing(self, tmp_path):
        with pytest.raises(ValueError, match="nomatch"):
            sessionRecord.set_lifecycle([_SID, "nomatch"], "archived", tmp_path)

        assert sessionRecord.read(_SID, tmp_path) == {}

    def test_an_invalid_state_raises_before_resolving(self, tmp_path):
        with pytest.raises(ValueError, match="bogus"):
            sessionRecord.set_lifecycle([_SID], "bogus", tmp_path)

    @pytest.mark.parametrize("state", ["open", "paused", "temp", "archived"])
    def test_cli_sets_the_state_and_prints_each_session(self, tmp_path, capsys, state):
        assert sessionRecord.main(["lifecycle", state, _SID, _PRED, "--dir", str(tmp_path)]) == 0

        assert capsys.readouterr().out.splitlines() == [f"{state}: {_SID}", f"{state}: {_PRED}"]
        assert _json(tmp_path)["lifecycle"] == state

    def test_cli_refuses_an_unknown_state(self, tmp_path, capsys):
        with pytest.raises(SystemExit) as raised:
            sessionRecord.main(["lifecycle", "bogus", _SID, "--dir", str(tmp_path)])

        assert raised.value.code == 2
        assert "bogus" in capsys.readouterr().err

    def test_cli_fails_with_a_message_for_a_bad_target(self, tmp_path, capsys):
        assert sessionRecord.main(["lifecycle", "archived", "nomatch", "--dir", str(tmp_path)]) == 1

        assert "No session record matches 'nomatch'" in capsys.readouterr().err
