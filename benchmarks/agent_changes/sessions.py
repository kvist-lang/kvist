"""Replay trusted candidate snapshots with externally supplied per-attempt usage."""

import hashlib
import json
import subprocess

IDENTITY = ("case", "model", "tokenizer", "revision", "protocol")
COUNTERS = ("input_tokens", "cached_input_tokens", "output_tokens", "elapsed_ms", "tool_calls")


class Rejected(RuntimeError):
    """An acceptance check failed. Harness errors should still stop the run."""


def read_sessions(path, cases):
    sessions = json.loads(path.read_text())
    if not isinstance(sessions, list) or not sessions:
        raise ValueError("expected a nonempty array of sessions")
    seen = set()
    for session in sessions:
        if not isinstance(session, dict) or set(session) != {"id", "attempts", *IDENTITY}:
            raise ValueError(f"each session requires id, attempts and {', '.join(IDENTITY)}")
        for key in ("id", *IDENTITY):
            if not isinstance(session[key], str) or not session[key].strip():
                raise ValueError(f"missing session {key}")
        name = session["id"]
        if name in seen or session["case"] not in cases:
            raise ValueError(f"{name}: duplicate id or unknown case")
        seen.add(name)
        attempts = session["attempts"]
        if not isinstance(attempts, list) or not attempts:
            raise ValueError(f"{name}: expected at least one attempt")
        for i, attempt in enumerate(attempts, 1):
            label = f"{name} attempt {i}"
            if not isinstance(attempt, dict) or set(attempt) != {"candidate", "files", *COUNTERS}:
                raise ValueError(f"{label}: expected candidate, files and {', '.join(COUNTERS)}")
            for key in COUNTERS:
                if type(attempt[key]) is not int or attempt[key] < 0:
                    raise ValueError(f"{label}: {key} must be a nonnegative integer")
            if attempt["cached_input_tokens"] > attempt["input_tokens"]:
                raise ValueError(f"{label}: cached input exceeds total input")
            files = attempt["files"]
            if not isinstance(files, list) or any(not isinstance(f, str) or not f.strip() for f in files):
                raise ValueError(f"{label}: expected a list of touched file names")
            candidate = attempt["candidate"]
            if candidate is not None:
                if not isinstance(candidate, str) or not candidate.strip():
                    raise ValueError(f"{label}: expected a candidate path or null")
                # Read once. A missing snapshot is an incomplete export, not a failed edit.
                attempt["candidate"] = (path.parent / candidate).read_text()
    return sessions


def replay(sessions, check):
    results = []
    groups = {}
    for session in sessions:
        identity = {k: session[k] for k in IDENTITY}
        key = tuple(identity.values())
        if key not in groups:
            groups[key] = dict(identity, sessions=0, attempts=0, first_pass=0, successes=0,
                               files_touched=0, **dict.fromkeys(COUNTERS, 0))
        group = groups[key]
        group["sessions"] += 1
        usage = dict.fromkeys(COUNTERS, 0)
        touched = set()
        attempts = []
        for submission in session["attempts"]:
            attempt = submission.copy()
            source = attempt.pop("candidate")
            touched.update(attempt["files"])
            for counter in COUNTERS:
                usage[counter] += attempt[counter]
            group["attempts"] += 1
            if source is None:
                attempt["outcome"] = "no_submission"
            else:
                attempt["candidate_sha256"] = hashlib.sha256(source.encode()).hexdigest()
                try:
                    check(session["case"], source)
                except subprocess.TimeoutExpired:
                    attempt["outcome"] = "timeout"
                except Rejected:
                    attempt["outcome"] = "rejected"
                else:
                    attempt["outcome"] = "accepted"
            attempts.append(attempt)
        # A later regression counts. Never pick the best submission in a session.
        group["first_pass"] += attempts[0]["outcome"] == "accepted"
        group["successes"] += attempts[-1]["outcome"] == "accepted"
        for counter in COUNTERS:
            group[counter] += usage[counter]
        group["files_touched"] += len(touched)
        usage.update(files_touched=len(touched), total_tokens=usage["input_tokens"] + usage["output_tokens"])
        results.append(dict(identity, id=session["id"], attempts=attempts, usage=usage))

    for group in groups.values():
        total = group["input_tokens"] + group["output_tokens"]
        group["total_tokens"] = total
        group["tokens_per_success"] = total / group["successes"] if group["successes"] else None
        group["first_pass_rate"] = group["first_pass"] / group["sessions"]
        group["success_rate"] = group["successes"] / group["sessions"]
    return {"sessions": results, "groups": list(groups.values())}
