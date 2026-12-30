# The first successful projection

Ro Agent Ops checks when a backup first succeeded after an incident.
Several checks can satisfy the time window. Preserve their input order,
ignore other components and stop at the first healthy observation in
the window. The caller only needs its timestamp.

```clojure
(let [[stamp _] (some
                  (fn [check: Check] -> [value: f64, ok: bool]
                    (return check.observed_at
                      (and (= check.component component) check.ok
                           (> check.observed_at incident.last_seen)
                           (<= check.observed_at (+ input.now 60)))))
                  input.checks)]
  stamp)
```

The original function returns zero for a miss. This caller can therefore
discard the flag. Most callers should check it. A successful `false`,
zero or Data `nil` stops [some](../../../docs/packages.md#core-collections)
just as any other successful value does. A native `keep` with the same
callback would collect every successful result.

| Version | Result on a match | Result on a miss |
|---|---|---|
| Original loop | Return the timestamp directly. | Return zero. |
| `find` | Return the check and read its timestamp. | Read the timestamp from a zero-valued check. |
| `some` | Return the timestamp and a success flag. | Return a zero timestamp and a false flag. |

The loop remains the shortest way to express this particular check.
The generated `some` reduction takes the component, incident and input
as explicit callback arguments. It accumulates only a timestamp. The
[implementation](../../../src/kvist/coll/algorithms.kvist) uses `reduce`
and `reduced`. The compiler registers the name for automatic lookup.
The [library tests](../../../examples/coverage/packages/core-collection-tests.kvist)
exercise borrowed views, managed results, empty inputs and exact callback
counts. The [reduction-only source](../../static-extensions/stdlib/main.kvist)
counts pulls independently of the callback.

## Reproduce

Run from the Kvist repository with a local Ro Agent Ops checkout
containing revision `d786250540e515a730e2e3c2edd0a32917393e6a`.

```sh
python3 experiments/core-foundations/first-success/verify.py \
  --ro ~/Projects/ro/ro-agent-ops
```

The [driver](verify.py) reads three pinned Git blobs into a temporary
directory. Supply `--compiler /path/to/kvist` to reuse a standard build.
On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, all three variants
passed all 21 application tests with the same 33 ownership warnings.
Those tests run without memory tracking because the full suite has
other leaks. The separate [tracked probe](probe.kvist) runs the same three
lookups with each parser. It checks the strict lower bound, inclusive
upper bound, the order of two valid timestamps, a miss and an empty input.

| Key parsing across three calls | Loop | `find` | `some` |
|---|---|---|---|
| Original `(get (strings.split incident.key ":") 0)` | 3 allocations, 3 frees | 3 allocations, 3 frees | 3 allocations, 3 frees |
| Borrowed `strings.split_iterator` | 0 allocations | 0 allocations | 0 allocations |

All six runs ended with zero outstanding bytes and the same two ownership
warnings elsewhere in the imported modules. The original split creates
an array of string descriptors. After copying the selected descriptor,
Kvist can free the temporary array. Its text still borrows the incident
key. The iterator reads the first part without allocating the array.
The probe measures allocations, not execution time.

The [core tests](../../../examples/coverage/packages/core-collection-tests.kvist)
also exercise callbacks that allocate before deciding whether to return a
hit. Direct `some`, `keep` and `keep-indexed` calls release rejected fresh
dynamic arrays of plain elements. The tests explicitly free successful
results and mutate borrowed inputs after rejection to check that a callback
with the same signature can safely return a view instead.
