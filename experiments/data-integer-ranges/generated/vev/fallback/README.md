# Who owns the result after a failed fast path?

The [reduction](main.kvist) follows Vev's `query-relation-dedupe-step`.
A hit transfers the first row to the caller. A miss discards that row
and builds another. The caller owns one dynamic array per call.

Run from the repository root with a standard Kvist executable. No Vev
checkout is required.

```sh
here=experiments/data-integer-ranges/generated/vev/fallback
python3 -B "$here/verify.py" --compiler ./kvist
python3 -B "$here/verify.py" --compiler ./kvist --require-clean
```

The driver checks the generated Odin before running each test under
memory tracking. The hit must exit before the first row is released.
The miss must release it exactly once before building the fallback.
The test exercises both paths and checks the two resulting lengths.

| Variant | Miss cleanup | Caller cleanup | Row slot |
|---|---|---|---|
| explicit | direct | direct | first |
| automatic | direct | inferred | first |
| slice (`make []int`) | direct | inferred | first |
| inferred-miss | inferred | inferred | first |
| second-slot | direct | inferred | second |
| named-release | helper | inferred | first |
| join | helper for each failed attempt | inferred | first |

The [join reduction](join/main.kvist) follows the pair of attempts inside
one guard in `query-relation-join`. The test skips both attempts, succeeds
on the first, succeeds on the second and misses both. It checks the result
length for each of those four calls.

At `233d5ebe`, the join reports four KVO008 warnings and the other
variants report two each. The explicit test passes with memory tracking.
The other variants lack caller cleanup and are compiled only.
With `--require-clean`, all seven must run without
ownership warnings. Each inferred caller must defer exactly one delete
per result.

The [controls](controls/main.kvist) are always compile-only. They mix
borrowed and owned results in both directions and return a row after
direct deletion or transfer to a cleanup helper. All four calls must
retain KVO008 and omit automatic deletion. The two stale returns must
also report KVO003 at the return site.
