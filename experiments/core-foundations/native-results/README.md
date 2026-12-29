# P70. Native slice results in a value protocol

A [reader](reader/reader.kvist) returns a slice and a status. The two
[adapters](buffers/buffers.kvist) give that slice different lifetimes.
Enable `KVIST_EXPERIMENTAL_EXTENSIONS` to run this trial.

```clojure
(defprotocol Readable
  (read [x: $Self] -> [items: []int ok: bool]))

(defn forward [x: (Readable $T)] -> [values: []int valid: bool]
  (read x))
```

The compiler selects the implementation from the receiver. Its return
paths determine who owns the slice. Calling through `forward` or through
the additional generic `relay` preserves that choice.

| Receiver | Returned storage | Consumer |
|---|---|---|
| `Fresh` | The adapter allocates three integers with `make` | The consumer releases the slice on scope exit or transfers it to its caller. |
| `View` | The adapter returns an input field | The original caller keeps the storage alive. Mutations through the result affect the original. |

The [driver](verify.py) changes the body of the same adapter while keeping
the signature and calling source fixed. `symbols` on the adapter reports
`result-borrowed=0:0` for a view and `result-owned=0` for an allocation.
`lifetimes --calls` reports the same distinction on the direct call and
after two forwarding calls. Inspect the concrete call to learn which
implementation supplies the storage.

The status describes the read. Both adapters return a populated slice
on failure too. Use `try` when the partial result can be discarded.

```clojure
(defn- read-twice [x: b.Fresh y: b.View] -> [n: int ok: bool]
  (let [a (try (r.relay x))
        c (try (r.relay y))]
    (return (+ a[0] c[0]) true)))
```

The [tests](main.kvist) call this function with two successes, then
with the first and the second read failing in turn. The allocator must
record three allocations, three releases and zero live bytes. If a
partial result is useful, bind both slots and return them explicitly.
The `keep-alias` example does this even when the read fails.

The generic wrappers can also use `try` themselves. In the reader
package, `checked` consumes the first element and `take-result` forwards
the full slice on success. Both work with either adapter. Returning
a borrowed result still requires the original storage to stay live.

The tests also exercise guarded bindings, discarded results, nested
initializers and local aliases. A separate protocol returns
`[a: Data rows: []int b: Data ok: bool]`. Each Data reference can be
retained, transferred or discarded independently of the native slice.

## Limits

Use one native slice of plain elements in a named result tuple. The
adapter must prove consistent ownership for that slot on every return
path. Returning a borrowed field on one path and a fresh allocation on
another fails this check. A forwarding procedure must also keep a
borrow rooted in an input. Returning a local array through a reader
or returning a subslice of its fresh result fails the check. Attaching
`:defer` or calling `delete` on a borrowed slice is an error, including
through a local alias or a nested `let`. Use `try` or explicit returns for an owned
slice. The `:or-return` form could overwrite a live result and is rejected.

## Verify the consumer after an edit

Run `python3 experiments/core-foundations/native-results/verify.py`
from the repository root. Pass `--compiler PATH` to use an existing
extensions build. The [verifier](verify.py) runs all 22 tests with
memory tracking in debug and optimized builds. It compares
`lifetimes --calls` with the emitted Odin.

The [consumer](app/main.kvist) writes through a direct call and a
twice-forwarded call, then reports two values in the original storage
and three allocator counters. A temporary copy changes the adapter
body while keeping the signature, file size and timestamp fixed.

| Adapter body | Original values | Allocations | Releases | Live bytes |
|---|---|---:|---:|---:|
| Return the input field | 7, 8 | 0 | 0 | 0 |
| Return a new slice | 3, 4 | 2 | 2 | 0 |
| Restore the input field | 7, 8 | 0 | 0 | 0 |

Cached and uncached builds must agree in flat and packaged mode. The
verifier then introduces the mixed ownership error and checks that
restoring the original adapter restores the working consumer. Each
of these five steps compiles the consumer twice with the cache enabled
and once with caching disabled in each mode.
