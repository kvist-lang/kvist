# Existing Kvist applications

The [opt-in verifier](verify.py) checks what happens to existing callers
when core collection names become available. It uses the
same application source, dependency revisions and standard library path
with three separately built compilers. Each mode gets a fresh compiler cache.

Run from the Kvist repository root. The parent directory must contain
the selected local Git repositories. The ordinary compiler tests have
no dependency on them.

```sh
python3 -B experiments/static-extensions/corpus/verify.py --repos ..
python3 -B experiments/static-extensions/corpus/verify.py --repos .. \
  --project kvist-ui --project statecharts
```

To reuse matching compilers, pass `--legacy`, `--default` and
`--experimental` with the corresponding binary paths. The first is built
with `-define:KVIST_CORE_COLLECTIONS=false`, the second with no flags
and the third with `-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`.
Each omitted binary is built in the temporary directory.

The verifier reads pinned Git objects into a temporary directory. It
copies source and compile-time assets, leaving local changes and data
outside the snapshot. Radar dependencies use their recorded gitlinks.
Keep those objects in the submodules or corresponding `kvist-*` siblings.
Brev imports the Odin portion of `kvist-http` at `d9ffff32`. No network
fetch, project bootstrap, server or live provider is required.

For each entry point the verifier compares the emitted package graph,
source maps and ownership diagnostics byte for byte. It then runs
`kvist check` through Odin. The selected tests use synthetic inputs with
memory tracking. The statechart demo must print `true`. Only explicitly
listed tests and this demo are executed.

## Observations on 26 December 2026

P21 rerun of the `3e6afb4f` comparison on macOS arm64 with Odin `dev-2026-09:a2fb372b7`.
The earlier application pass is recorded in the
[compatibility results](../../../docs/implementation-results-2026-12-25.md#application-compatibility).
Counts are per mode. Files include copied Odin runtime support. Warnings
come from compiling the original entry points with ownership auditing.
Several applications share dependencies and can report the same warnings.

| Project | Revision | Odin files | Warnings | Tracked tests |
|---|---|---:|---:|---:|
| kvist-ui | `d07e728c` | 6 | 0 | 4 |
| kvist-http | `b47b134c` | 3 | 0 | 0 |
| statecharts | `9e82885f` | 3 | 0 | 0 |
| csvproof | `01202629` | 2 | 0 | 0 |
| eiendom | `504ac594` | 2 | 0 | 0 |
| saftlint | `0777b7b3` | 7 | 5 | 0 |
| temporal-sdk-odin | `b081ec75` | 2 | 0 | 0 |
| kraftradar | `e1e2327c` | 20 | 15 | 4 |
| fiskeriradar | `a6645337` | 8 | 15 | 19 |
| mineralradar | `be0887d6` | 10 | 17 | 31 |
| varemerkeradar | `9bcc8d12` | 21 | 120 | 6 |
| brev | `e46f06f3` | 66 | 300 | 9 |
| Total | | 150 | 472 | 73 |

The selected source programs produced identical code, maps and
diagnostics in all three configurations. The previous run reported 479
warnings. The seven fewer reports are all in Varemerkeradar. The check covers
unchanged use of core names. See the [process adapter](../consumers/README.md)
for an application opting into a new protocol implementation.

## Ownership of returned strings

The earlier move from 686 to 479 warnings eliminated 152 in Brev.
Its helpers can delete an old string field and immediately replace it
with a clone through a pointer. The caller still owns the new field.
The [provenance tests](../../../tests/compiler_result_provenance_test.odin)
also check the cases where a pointer alias or an intervening return
prevents that conclusion.

The four radar applications all decode query parameters. Checking every
early return exposed 184 calls where Kvist could not classify the first
result of `core:net`'s `percent_decode`. With the default allocator Odin
returns a new string on success and a zero string on failure. Applying
that rule to the first result removed those intermediate warnings. The
compiler still reports uncertain results where a borrowed value and a
fresh string can leave the same function. The counts include shared
source and represent call sites across four programs.

## Brev and Varemerkeradar

In Brev, Odin fields such as `start_text` have a JSON tag following
`string`. The tag used to become part of the inferred type. The
[import tests](../../../tests/compiler_imports_test.odin) check tags with
embedded punctuation, grouped declarations and an actual branch mismatch.

Brev also uses an integer parameter named `count` in two functions that
call `(count account-name)`. All three builds preserve lexical shadowing.
The verifier requires both expected Odin errors on this revision. It
then imports `kvist:core` and qualifies the call as `core.count` in the
temporary copy. The full application then passes Odin checking. The nine
people-index tests use this copy and no email account. A new Brev pin
must pass the ordinary check without the historical accommodation.

An alias stored conditionally in a native array exposed a premature
string release. The [tracked regression](../../../examples/coverage/packages/ownership-transfer-tests.kvist)
checks that conditional append transfers ownership only on the taken
path, including when the append result is discarded. The actual
people-index test checks that two synthetic email aliases still
resolve to one record after storage.

Varemerkeradar exercises two deferred edit-distance buffers that
exchange places in a loop. The six matching tests check normalization
and ranking. The full entry point additionally checks that an
independent string result can outlive a temporary input.
