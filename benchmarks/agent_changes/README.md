# Measuring a verified edit

Each task has a starting file, a reference edit and independent checks.
Give the agent only `start.*` and the task text. Preserve the submitted
file before giving feedback. The runner compiles and runs **trusted code**
in a temporary directory. It does not sandbox the candidate.

| Task | Instructions |
| --- | --- |
| Invoice | Add a second parameter, minimum (same signed integer type as amount), to the invoice total function. Include only paid invoices with amount at least minimum. Empty input totals zero. Use one pass and no intermediate collections. Keep the existing function name and invoice type. |
| Borrow | Return the last two values of the local array. Give the caller an independent mutable result per call. Preserve the element type and function name. The caller must be able to free the result once. |
| Record | Add an `active` boolean to the end of `User` and set it to true in `sample`. Keep the imported `json.defencoder` declaration and its public name. The external key for `user-id` stays `:id`. |

Run from the repository root. The full suite requires Odin and Rust.
Only the record exercise needs the experimental typed macro compiler.
The default invocation builds it locally. To check one submission, select
one of `invoice.kvist`, `invoice.rs`, `borrow.kvist`, `borrow.rs` and
`record.kvist`. Pass `--compiler` to supply a compatible Kvist executable.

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
  Kvist issues a default `KVO005` warning and still accepts it. Rust
  rejects the return with `E0515`. The repairs use a shallow copy of
  integers in `slice.clone` or `to_vec`. Two calls must yield independent
  results. Kvist uses explicit caller cleanup with memory tracking.
  There is no fallible operation after acquisition in this fixture.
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

## A controlled follow-up

Freeze the compiler, model version, task, supplied context, tools, cache
state, target and build flags before starting. Record the first submission
and every repair, including failures. For each attempt retain input tokens
(including tool responses), the cached subset, output tokens, elapsed time,
tool calls, files changed and acceptance outcome. Count cached input once.
Report first-pass and eventual success separately. Divide total input plus
output across all attempts by the number of successful changes. If none
succeed, report the full cost and zero successes.

Full session usage and a blind human review were unavailable for this
pilot. Have a reviewer explain the code, ownership and costs, then make
a follow-up change without the agent transcript. Record the time and
mistakes. Measure runtime, allocations and peak memory separately under
comparable release settings. See the [implementation plan](../../docs/implementation-plan.md#measuring-agent-assisted-changes).
