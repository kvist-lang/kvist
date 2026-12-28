# P78. Derive membership from lookup

A table already reports whether a key is present. For a dense sequence
of counters the index alone answers that question. The [operations
package](ops/ops.kvist) expresses both cases with ordinary Kvist and
the experimental overload rules.

```clojure
(defn- by-lookup [xs: (q.Lookup $C) key: int] -> bool
  (let [[_ found] (q.lookup xs key)] found))

(defn- in-range [xs: c.Counts key: int] -> bool
  (and (>= key 0) (< key (len xs.items))))

(def contains? (overload by-lookup in-range))
```

The generic function only needs the status. It can omit the item
variable because the value never appears in its signature. The
[lookup example](../lookup/README.md) uses `(Lookup $C $V)` when a
fallback or a callback also needs the value type.

```clojure
(defn all-present? [xs: (q.Lookup $C) keys: []int] -> bool
  (for [key keys]
    (when (not (contains? xs key)) (return false)))
  true)
```

The [tests](main.kvist) define a third receiver in the consuming
package. It implements only `Lookup`. No keys cause no lookups.
For `[1 2 -1 3]` the first missing key stops the loop after three
calls. The value at each successful key is zero.

## Where to put a default

Start with an ordinary generic function when an operation follows
from an existing protocol. A library can put a known concrete fast
path in the same overload group. Both functions must agree on presence
at the boundaries. The specialized check here depends on a dense
representation with no gaps.

The package that declares `contains?` knows about `Counts`. A third
party can add a new `Lookup` adapter and receive the generic behavior.
This experiment does not let that adapter replace the library's choice
of `contains?`. Independent overrides would need rules for competing
implementations, visibility and selection.

Run `python3 experiments/core-foundations/verify.py`. The verifier
checks both member orders, replaces the group with an ordinary generic
function and restores it. The [application](app/main.kvist) must print
`true false true true` throughout. It inspects direct calls and calls
inside `all-present?` in the generated Odin. Only the generic version
needs to read the counter to test membership.
