# Measuring a verified edit

Each task has a starting file, a reference edit and independent checks.
Give the agent only `start.*` and the task text. Preserve the submitted
file before giving feedback. The runner compiles and runs **trusted code**
in a temporary directory. It does not sandbox the candidate.

| Task | Instructions |
| --- | --- |
| Invoice | Add a second parameter, minimum (same signed integer type as amount), to the invoice total function. Include only paid invoices with amount at least minimum. Empty input totals zero. Use one pass and no intermediate collections. Keep the existing function name and invoice type. |
| Borrow | Return the last two values of the local array. Give the caller an independent mutable result per call. Preserve the element type and function name. The caller must be able to free the result once. |
| Retries | Convert a complete batch of retry delays from seconds to milliseconds. Only values from 0 through 3600 inclusive are valid. Preserve order, duplicates and empty input. Reject the entire batch on any invalid value and release any partial result. Keep the signature. Return an empty array and false in Kvist or None in Rust on failure. |
| Record | Add an `active` boolean to the end of `User` and set it to true in `sample`. Keep the imported `json.defencoder` declaration and its public name. The external key for `user-id` stays `:id`. |

Run from the repository root. The full suite requires Odin and Rust.
Only the record exercise needs the experimental typed macro compiler.
The default invocation builds it locally. To check one submission, select
`invoice`, `borrow` or `retries` with the `.kvist` or `.rs` extension,
or `record.kvist`. Pass `--compiler` to supply a compatible Kvist executable.

```sh
python3 -B benchmarks/agent_changes/verify.py
python3 -B benchmarks/agent_changes/verify.py --case invoice.kvist --candidate /tmp/solution.kvist
python3 -B benchmarks/agent_changes/verify.py --case invoice.rs --candidate /tmp/solution.rs
```

Add `--tokenizer o200k_base` for source counts with an installed
`tiktoken` and its vocabulary. Hashes identify the start, submitted text,
checks and compiler. Save the JSON and the Git revision with the run.
Keep stderr and the submission on failure. The runner exits nonzero.

## What the checks establish

- The invoice tests include unpaid rows above the minimum, equality,
  negative amounts, empty input and mixed rows. A check on generated Odin
  looks for one loop and common allocation calls. Review the body and
  callees in both languages before making a performance claim.
- The borrow task first checks the invalid program without running it.
  Kvist rejects the return with `KVO005` and points to the local array.
  Rust rejects the return with `E0515`. Earlier Kvist runs accepted the
  starter with a warning. Keep those runs separate when comparing results. The repairs use a shallow copy of
  integers in `slice.clone` or `to_vec`. Two calls must yield independent
  results. Kvist uses explicit caller cleanup with memory tracking.
  There is no fallible operation after acquisition in this fixture.
- The [retry task](retries/solution.kvist) checks both bounds, invalid
  first and later entries, and cleanup after appending two values. The
  Kvist implementation deletes the partial buffer and returns `nil false`.
  This exposed a conservative `KVO008` on early returns. The compiler
  now recognizes an empty result when the successful path proves
  ownership of the array. The caller uses `:defer` for each result.
  The Rust implementation collects into an `Option` and drops the
  partial vector on failure.
- The record task uses the [actual generator](../../experiments/typed-macros/json/json.kvist).
  It checks a downstream client, its two call sites, declaration position,
  expansion, cache hits, a changed private helper, and a clean rebuild.
  A separate REPL session changes the layout, attempts an invalid
  replacement and checks that the previous definition still works.
  This library-specific exercise has no Rust score.

## First pilot on 27 December 2026

Four fresh agents each read a single invoice starter and were allowed
one edit, without tests, documentation or the reference solution. The
same account and inherited model configuration were used. Two runs per
language on macOS arm64 used Odin `dev-2026-09:a2fb372b7`, the typed
compiler and Rust `1.96.0` in edition 2024. Each check had a fresh cache.
The harness ran the same six behavioral assertions per language. A
review of the four submissions found single traversals and no temporary
collections in the accepted versions.

| Language and run | Starter tokens | First submission tokens | First check | After feedback |
| --- | ---: | ---: | --- | --- |
| Kvist 1 | 45 | 58 | Rejected `#(>= % minimum)` | Passed with typed `fn`, 67 source tokens |
| Kvist 2 | 45 | 64 | Passed | No retry |
| Rust 1 | 49 | 65 | Passed | No retry |
| Rust 2 | 49 | 65 | Passed | No retry |

Both Rust submissions were byte-identical. Counts use `o200k_base`
with tiktoken 0.8.0 on the whole source file, including whitespace.
The first failure originally reported the transform arity. We changed
the diagnostic to point at `#` and include a typed callback. That agent
then received the new diagnostic and one more edit. Changing the
compiler mid-trial makes this a diagnostic development exercise.
The sample cannot establish language or model rankings.

## Retry pilot on 27 December 2026

Four fresh agents each received only the retry task above, the language
and the corresponding starter. Each had a single edit without tools,
test feedback or access to the solution. We used the inherited model
configuration throughout and verified the returned code blocks with
a final newline, each with a fresh cache. The toolchains, target and
source tokenizer were the same as in the invoice pilot.

| Submission | Starter tokens | Submitted tokens | First check | Source SHA-256 prefix |
| --- | ---: | ---: | --- | --- |
| Kvist 1 | 58 | 90 | Passed | `05db4d1f2554` |
| Kvist 2 | 58 | 85 | Passed | `f548e1521592` |
| Rust 1 | 36 | 56 | Passed | `35fa20e24f85` |
| Rust 2 | 36 | 56 | Passed | `35fa20e24f85` |

Both Kvist edits delete the partial array. The first returns a fresh
empty array. The second returns `nil false`, matching the reference.
Rechecking the second edit with the previous compiler at `e38fd285`
produced four conservative `KVO008` warnings. The new compiler reports
none and the memory tracker is clean. The identical Rust edits use
`then` and `collect` to stop at the first invalid item. That solution
is shorter on this task. These counts cover the source file only.
Full session usage, runtime comparisons and independent human review
remain unmeasured.

## Measuring complete sessions

Freeze the model version, task revision, target, build flags, prompt,
supplied context, permitted tools, cache policy and edit budget before
starting. Keep every session, including abandonments. Save each source
submission separately and export **usage counters only** from your
runner. No transcript or API access is needed. Keep raw submissions and
usage outside this repository.

For a replay, prepare a JSON array of sessions. Each session requires
a unique `id`, the `case` including its extension, `model`, `tokenizer`,
the starting `revision`, a `protocol` identifying the frozen conditions
and a nonempty `attempts` list in chronological order. All identifiers
are strings. Each attempt has these fields.

| Field | What to record |
| --- | --- |
| `candidate` | Saved source path relative to the JSON file, or `null` if there was no submission |
| `files` | Array of project file names touched during this attempt |
| `input_tokens` | Total input including tool responses and cached tokens |
| `cached_input_tokens` | Cached subset of the input |
| `output_tokens` | Output tokens from the same usage export |
| `elapsed_ms`, `tool_calls` | Wall time in milliseconds and tool calls |

Use nonnegative integer **increments** per attempt. Convert cumulative
meters to differences before replaying. If the runner already counted
tool replies in model input, do not add them again. Missing snapshots,
unknown fields, duplicate sessions and invalid counters stop the run.
The runner cannot detect sessions omitted by an exporter.

```sh
python3 -B benchmarks/agent_changes/verify.py --sessions /tmp/runs.json > /tmp/results.json
python3 -B benchmarks/agent_changes/test_sessions.py
```

Only replay trusted sources. Each invocation uses one toolchain. The
runner checks each selected reference solution first, then replays each
submission in its own directory with a fresh cache. A successful report
can contain rejected submissions, timeouts or sessions with no submission.
These count as failures. Inspect `sessions` for per-attempt outcomes, source
hashes and session usage. `checks` identifies the reference fixtures.
Toolchain details apply to the entire report. Save the verifier revision
and the build flags of any externally supplied compiler alongside it.

The `groups` array separates cases, models, tokenizers, starting revisions
and protocols. First-pass and final rates count the first and last
attempt, respectively. Files touched are distinct within each session.
Every attempt contributes to total input plus output. Cached input is
already included. Divide the total by sessions ending in success.
When none succeed, `tokens_per_success` is `null` and the total remains
visible. The optional source tokenizer never supplies session usage.

## Further measurements

Full session usage and a blind human review were unavailable for the first
pilot. Have a reviewer explain the code, ownership and costs, then make
a follow-up change without the agent transcript. Record the time and
mistakes. Measure runtime, allocations and peak memory separately under
comparable release settings. See the [implementation plan](../../docs/implementation-plan.md#measuring-agent-assisted-changes).

## Retry propagation on 27 December 2026

We replayed three hand-written candidates with the same `retries.kvist`
checks, fresh caches and the standard compiler. Each passed the bounds,
order, failure and tracked-memory checks without ownership warnings.
Counts use `o200k_base` and tiktoken 0.8.0 on the whole submission including
the final newline. These are source counts. No agent sessions were scored.

| Candidate | Tokens | SHA-256 prefix |
| --- | ---: | --- |
| [Inline validation](retries/solution.kvist) | 85 | `f548e1521592` |
| Shared validator and explicit failure branch | 136 | `10099b3d36a4` |
| Shared validator and [`try`](../../experiments/try/retries/main.kvist) | 111 | `7cead5d2491d` |

To reproduce the last candidate, take the two definitions from the
linked fixture, from `(defn delay-ms` through `(return out true)))`.
For the middle candidate, replace the whole `append` line with this block
at the same indentation.

```clojure
      (let [[ms ok] (delay-ms n)]
        (when (not ok)
          (delete out)
          (return nil false))
        (append &out ms)))
```

Pass each file to `verify.py --case retries.kvist --candidate FILE --tokenizer o200k_base`.
When the validator already exists, `try` saves 25 tokens at the call
site. Extracting this one range check into a new function still costs
26 tokens overall. Use the shared validator when it serves a real API.
