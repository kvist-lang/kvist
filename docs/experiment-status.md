# What ships in Kvist

2 January 2027 · [Consolidation plan](consolidation-2026-12-29.md) ·
[Language](language.md) · [Packages](packages.md) · [Static protocols](protocols.md)

An experiment directory can contain both a regression for shipped behavior
and a comparison with a proposed design. The standard compiler is built
with `odin build src/cli/kvist`. A `-define:` option selects a compiler
build. It does not change an installed binary when passed to a Kvist program.

## Decisions by capability

| Status | Surface | Next check |
|---|---|---|
| Standard | [Exhaustive enum case](../experiments/exhaustive-case/README.md), [try](../experiments/try/README.md), [loop, recur and direct tail calls](../experiments/recur/README.md) | Keep diagnostics, cleanup and generated control flow covered by ordinary builds. |
| Standard | [Nested reductions with mapcat](transforms.md#expanding-a-reducible-value-with-mapcat) | Keep [invoice order, exact visit counts and early termination](../experiments/mapcat-reducible/README.md) covered across both reductions. |
| Standard | [Reusable transforms](../experiments/transform-bindings/README.md), eager [core operations](packages.md#core-collections) and the qualified [expansion helpers](../experiments/core-expansion/README.md#standard-kvist) | Preserve evaluation order, early exit and the distinction between eager output and a saved step. |
| Standard | [Automatic identity](../experiments/core-foundations/automatic-identity/README.md), direct calls and simple generic unary callbacks | Test installed source, shadowing, borrowed slices, native result cleanup and Data. The P71 compiler switch has been removed. |
| Standard | [Calling struct values](protocols.md#calling-a-struct-value) | Use [typed queries](protocols.md#exporting-a-typed-query) in the [Vev ledger](../experiments/callable/ledger/README.md) and [Ro planner](../experiments/ro-config/queries/README.md). Verify direct reads, optional results and client-side composition. |
| Standard | [Overloaded attribute readers](../experiments/functional-vev/attributes/README.md) and [borrowed text](../experiments/collection-contracts/text/README.md) | Select `keep` and `keep-indexed` from input types. Follow the [selected field](ownership.md#reading-a-text-field) and the fallback. [Associated text](../experiments/core-foundations/lookup/text/README.md) requires a proven source on each exit of a string and boolean pair. |
| Standard | [Generic zero defaults](language.md#calls) and [forwarding paired callbacks](../experiments/functional-vev/recovery/README.md) | Keep omission, explicit seeds and distinct callbacks with identical signatures covered across packages. |
| Standard | [Static method callbacks](protocols.md#using-a-method-as-a-callback) | Check the same saved pipeline on jobs and attempts, then [Vev terms and drafts](../experiments/functional-vev/fields/README.md). Keep the generic fallback policy as an explicit trial. |
| Standard | [Resumable runs](protocols.md#resuming-at-a-change-of-key), [key counts](packages.md#counting-by-a-key) and [transformed batches](transforms.md#sending-transformed-items-in-batches) | Check [two ordered indexes](../experiments/functional-vev/summaries/README.md), [borrowed keys](../experiments/collection-contracts/counts/README.md#who-owns-the-keys) and validation beyond a quota. |
| Standard | [Selection by key](packages.md#selecting-by-a-key) and [bounded writes](packages.md#writing-bounded-batches) | Check [ranking compatibility](../experiments/collection-contracts/extrema/compat/README.md), the [file reader](../experiments/collection-contracts/batches/README.md) and [buffered Vev journal](../experiments/functional-vev/journal/README.md#indexing-a-buffered-journal-in-batches). |
| Standard | [Running values and ordered visits](packages.md#a-final-value-a-history-or-an-effect) | Check the [file reader](../experiments/collection-contracts/rows/README.md) and [journal recovery](../experiments/functional-vev/journal/README.md) against the same [cursor contract](protocols.md#reading-from-a-cursor). |
| Standard | [Collection adapters, lookup and record projections](protocols.md#collection-contracts) | Check the [independent sources](../experiments/collection-contracts/README.md) and [functional Vev](../experiments/functional-vev/README.md) with memory tracking. |
| Standard | [Explicit protocol constraints and named adapters](protocols.md) | Keep ordering, queue policy, direct imports and rejected contracts covered in ordinary builds. |
| Standard | [Explicit function composition and predicates](packages.md#composing-functions) | Preserve bare transform `comp`, lexical scope, evaluation order and diagnostics. |
| Standard | [Native map selection and value updates](../experiments/core-foundations/native-maps/README.md) | Keep the explicit import, presence checks, shallow copies and static callback visible in the [package guide](packages.md#selecting-keys-and-updating-values). |
| Standard | [Checked integers](data.md#checked-integers) | Use `:integers :checked` on either reader, with or without strict key checks. [Tests](../experiments/data-integer-ranges/generated/README.md) cover mixed policies, nested errors and target widths. |
| Candidate | [Typed source macros and bounded comptime](../experiments/typed-macros/README.md), [ordinary helpers](../experiments/buildtime/README.md) and [macro hygiene](../experiments/macro-hygiene/verify.py) | Check scopes, dependency invalidation and target widths independently. Keep source macros available without these switches. |
| Provisional standard package | [Stateful library steps](transforms.md#write-a-stateful-library-step) via an explicit `kvist:xf` import | [Billing and distance](../experiments/open-transforms/standard/main.kvist) exercise a single offer per call, completion, cancellation and checked reduction. |
| Library trials | [Transformed counts](../experiments/collection-contracts/counts/README.md#counting-transformed-keys) and [buffered groups](../experiments/collection-contracts/pipeline/README.md) | Keep `tally.into!` explicit. A group can emit one independent summary after validation. |
| Library trials | [Building a lookup](../experiments/collection-contracts/construction/README.md) and [Vev task bookmarks](../experiments/functional-vev/summaries/README.md#refresh-bookmarks-from-the-project-index) | Use `into` for a fresh last-write-wins map. Keep the write count, duplicate policy and acceptance of partial input explicit in a local reducer when required. |
| Standard | [Independent text indexes](packages.md#independent-text-indexes) | [Build or update](../experiments/collection-contracts/text-index/README.md) the last text per scalar key using any `Reducible`. [Refresh](../experiments/collection-contracts/refresh/README.md) only after the source accepts the whole input. |
| Standard | [Keyed reductions and updates](packages.md#reducing-by-key) | Compare [Vev link previews](../experiments/functional-vev/summaries/README.md#preview-a-shared-prerequisite), [invoices](../experiments/functional-vev/invoices/README.md) and [Ro Next exports](../experiments/ro-config/keyed/README.md). Keep the destination and lifetime explicit. |
| Library trials | [Core foundations](../experiments/core-foundations/README.md) beyond the standard subset, [native distinct keys](../experiments/native-keys/README.md) and reduction-only variants in the expansion and binding trials | Decide names, representation and costs one family at a time. Prefer ordinary Kvist procedures where they express the contract. |
| Internal mechanisms | [Library transducers](../experiments/library-transducers/README.md), [open steps](../experiments/open-transforms/README.md), [owned groups](../experiments/owned-groups/README.md) and [framed delivery](../experiments/framed-stream/README.md) | Raw descriptors, borrowed output and multiple offers per call remain experimental. The ordinary sink in the delivery example works today. |
| Comparison controls | [Derivation](../experiments/derivation/README.md) and `build-call` in the [build-time comparison](../experiments/buildtime/README.md#comparing-typed-macros-with-the-earlier-generators) | Retain reproducible comparisons until typed macros cover the useful cases. Teach typed macros for generation and `comptime` for values in experimental builds. |
| Standard | [Native constructor patterns](language.md#constructor-patterns) | A [private Kvist planner](../src/kvist/core/internal/native_match.kvist) lowers nested patterns to a type switch. [Coverage](../experiments/native-match/README.md) and [capture tests](../experiments/native-match/ownership/README.md) include imported aliases, private declarations, an empty union and the REPL. |

The [application comparison](../experiments/compare_applications.py) and
[Odin matrix](../scripts/test_odin_matrix.py) are verification tools.
Neither defines language behavior.

## Compiler switches

These are the `KVIST_*` configuration keys in `src/odin/kvist`. The
matrix enables five optional switches together. Test each candidate
with its smallest required set as well.

| Key | Default | Scope |
|---|---|---|
| [KVIST_CORE_COLLECTIONS](../src/odin/kvist/experimental_extensions.odin) | `true` | Core referrals backed by `kvist:coll`, including `identity`. Setting it to false is a comparison build. This comparison also disables static protocols. The wider extensions build enables both. |
| [KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE](../src/odin/kvist/exhaustive_case.odin) | `true` | Legacy comparison switch for the shipped enum check. |
| [KVIST_EXPERIMENTAL_EXTENSIONS](../src/odin/kvist/experimental_extensions.odin) | `false` | Additional protocol methods, broader associated results, inline adapters and wider callback, transform and collection trials. |
| [KVIST_EXPERIMENTAL_TYPED_MACROS](../src/odin/kvist/macro_values.odin) | `false` | Typed macro parameters and `comptime`. Works independently of derivation. |
| [KVIST_EXPERIMENTAL_EXTERNAL_OWNERS](../src/odin/kvist/experimental_external_owners.odin) | `false` | [Library lifetime effects](ownership.md#experimental-external-owners) for handles returned by a library and invalidated by its owner. |
| [KVIST_EXPERIMENTAL_HYGIENE](../src/odin/kvist/macro_hygiene.odin) | `false` | Experimental local binding hygiene in templates. |
| [KVIST_EXPERIMENTAL_DERIVATION](../src/odin/kvist/experimental_derivation.odin) | `false` | Earlier `derive` generator interface. |
| [KVIST_EXPERIMENTAL_BUILD_CALL](../src/odin/kvist/experimental_build_call.odin) | `false` | Earlier helper call syntax. Also requires derivation. |
| [KVIST_DATA_MAP_INDEX_THRESHOLD](../src/odin/kvist/emit_data_map_index.odin) | `32` | Internal Data map indexing threshold. Minimum 2. Keep equality and lookup semantics stable when measuring it. |

## Reproduce the boundary

```sh
export KVIST_ROOT="$PWD/src/kvist"
python3 experiments/core-foundations/automatic-identity/verify.py
python3 experiments/protocol-candidate/verify.py
python3 experiments/core-foundations/installed-composition/verify.py
python3 scripts/test_odin_matrix.py "$(command -v odin)" --experimental --nrepl
```

The first command after setup builds a standard compiler and stages an
installed source tree. The next two compare standard and extensions-only compilers. The matrix archives a committed revision and checks the larger
configuration. Run the [full compiler tests](odin-compatibility.md) in
standard and six-flag configurations before integration. When a switch changes, update its row,
the ordinary-build regression and the appropriate public reference together.
