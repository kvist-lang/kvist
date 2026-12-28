# P60 · Named results in value protocols

The [record printer](../printing/README.md) returns an `out.Result` with
`written` and `err` fields. A caller that only needs to unpack the count
and error can use the [pair protocol](pair/pair.kvist) instead. Both
contracts are experimental and both use the same
[formatting procedure](../printing/version/version.kvist).

```clojure
(defprotocol Printable
  (print-to [x: $Self dst: io.Writer] -> [written: int err: io.Error]))

(defn report [x: (Printable $V) dst: io.Writer] -> [n: int failure: io.Error]
  (print-to x dst))
```

## Choosing a result

The [example](app/main.kvist) opts into two independent adapters. The
names `out` and `pair` distinguish the protocols even though both declare
`print-to` on the same version type. Each expression below writes the
version to the caller's writer once.

```clojure
(let [record (out.print-to v dst)
      [n err] (pair.print-to v dst)
      [written failure] (pair.report v dst)]
  (println record.written n written record.err err failure))
```

Use a record to store the result or pass it on as a single value. Use
named outputs when the caller normally destructures the result at once
or returns it directly from another procedure. The compiler checks
the number, order and types of the results. Result names belong to
each declaration. The [pair adapter](version/version.kvist) is free
to call the first slot `n` and the second `failure`.

An output error may arrive with a nonzero count, even on the last
byte. Both contracts preserve that count. A caller deciding whether
to retry must keep it. Use `try` only when dropping the other outputs
on failure is appropriate. The [tests](tests/main.kvist) demonstrate
`try` on an unrelated operation returning a pair of integer bounds
and a boolean status.

## Supported types and diagnostics

A value operation has a `$Self` parameter and no callback. Its result
vector uses ordinary named return syntax. Each slot must have a
concrete plain type. This includes plain scalars, aggregates that pass
Kvist's recursive plain-value check and imported Odin enums such as
`io.Error`. Only the selected implementation appears in a concrete
call. An `io.Writer` still invokes the destination's procedure pointer.
Operations that accept a generic callback continue to require a
single result.

The signature is checked even without an adapter. For example,

```clojure
(defprotocol Reader
  (read [x: $Self] -> [value: Data present: bool]))
```

fails on the result vector with
`read result 1 (value) must be a concrete plain value, got Data`.
The same restriction applies to strings, pointers, slices, dynamic
arrays and records containing borrowed or managed fields. Use an
ordinary typed function with an explicit cleanup or transfer point
for these cases.

The restriction follows from testing a prototype that allowed arbitrary
named results. On macOS arm64, a direct call returning a freshly built
single-item Data vector and a boolean leaked two allocations totaling
152 bytes. The generic wrapper released the same Data result. Returning
a newly allocated three-integer slice leaked 24 bytes in each path.
The ownership audit alone did not flag these cases. Both signatures now
fail before emission. Extending the model will require the selected
implementation's per-slot lifetime and cleanup facts to reach every
caller, including discarded results and early returns.

## Verification

```sh
python3 experiments/core-foundations/results/verify.py
```

The [verifier](verify.py) builds the extension compiler or accepts
`--compiler PATH`. Three tests run with memory tracking in debug and
optimized builds. Eight writer limits cover zero progress, a partial
prefix, an error on the final byte and success. The test with a
caller-backed builder observes zero allocations through
`context.allocator` across all three calls. A different writer may
allocate internally.

The verifier compares `lifetimes --calls` with emitted Odin, runs the
flat and packaged application and checks both cold and warm builds.
Changing one result type in the protocol or adapter must invalidate
a cached caller even when file size and timestamp stay fixed. Restoring
the signature must restore the output. The
[compiler tests](../../../tests/compiler_protocol_results_test.odin)
cover malformed declarations, mismatched implementations, aliases,
nested borrows, managed outputs and pointers to imported enums.
