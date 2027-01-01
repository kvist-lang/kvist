# Keep the last text for each key

An index of borrowed strings is enough if the original rows stay alive.
Use `kvist:coll/text-index` when the table must outlive them. The projection
supplies one key and one string per row. A later row replaces the previous
text for that key, including when the new string is empty.

```clojure
(import idx "kvist:coll/text-index")

(defstruct Note [channel: int text: string])
(defn delivery [n: Note] -> [key: int text: string]
  (return n.channel n.text))

(defn show-latest [rows: []Note]
  (let [[messages complete] (idx.build delivery rows)]
    (when (not complete) (return))
    (defer (idx.destroy! (addr messages)))
    (for [channel text messages] (println channel text))))
```

| Operation | Result on allocation failure |
| --- | --- |
| `(idx.build delivery rows)` | Frees all partial results and returns a zero map and `false`. Empty input succeeds. |
| `(idx.copy-into! delivery (addr messages) rows)` | Stops at the failed row and returns `false`. Earlier writes stand and a failed replacement preserves the previous value for that key. |
| `(idx.refresh! delivery accept? (addr messages) rows)` | Frees the candidate and preserves the previous table. A rejected source has the same effect. |

All three use [keyed reduction](../../../docs/packages.md#reducing-by-key).
A source only needs `coll.Reducible`. With `build` and `copy-into!`,
the boolean covers the index's own allocations. Check the source
separately. With [refresh!](../refresh/README.md), supply a predicate
that checks the source after the build. The old table is released only
when that check succeeds. An accepted empty input clears the table.

## Ownership

* Keys must be integers, booleans, enums or runes. Only the text is
  cloned. The [compile-only control](borrowed-key.kvist.in) checks that
  a string key is rejected.
* Start with an empty native map or reuse one populated exclusively by
  these operations. Keep the same context allocator for the copies,
  replacements and destruction. The map can have its own allocator.
* Reads borrow a value until its next replacement or destruction.
  The current value can be the input to its own replacement because
  cloning happens first. Later inputs must still be valid when read.
* Call `idx.destroy!` once per owned table, including after a partial
  update. It releases the remaining strings and the map. A plain
  `delete` of the map would leave the strings allocated.

[Ro Next](../../ro-config/keyed/README.md#keep-the-last-ids-after-releasing-the-rows)
builds an index from locally decoded rows.
[Vev](../../functional-vev/borrowed/README.md#keep-the-latest-address-per-account)
fills a reserved table before closing the database. Both keep their
own key selection and source lifetime rules.

Run the [tests](main.kvist) with a matching compiler and package root.

```sh
./kvist test experiments/collection-contracts/text-index/main.kvist --track-memory --ownership-audit
```

The tests use a reduction-only signal to count offers, a bounded map
allocator to fail insertion and growth, and a fixed pool with tracked
frees to verify cleanup of a failed build.
