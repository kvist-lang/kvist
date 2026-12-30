# Selecting and updating native map entries

The [four core procedures](../../../src/kvist/core/maps.kvist) work
through an explicit import in the standard compiler. See the
[package guide](../../../docs/packages.md#selecting-keys-and-updating-values)
for the complete inventory example.

```sh
kvist test experiments/core-foundations/native-maps/main.kvist --track-memory --ownership-audit
```

The [tests](main.kvist) check presence, copies and storage.

| Case | Result |
|---|---|
| Zero stock and a missing key | The zero survives selection and becomes a present false flag. The missing key never reaches the callback. |
| Empty source, empty selection or only misses | The result is empty. The callback would panic if called. |
| Repeated requests | A counter attached to each row records one update per distinct selected key. Native iteration order is unspecified. |
| New map of records | Changing a copied record leaves the source intact. Another test reads a copy after the source map is gone. |
| New map of slices | A write to a subslice reaches the original byte allocation. The caller owns that allocation and each table gets its own `:defer`. |
| Equal string keys with different backing | The selected key has the same data pointer as the requested key. Keep the requested string's bytes live. |
| Reordered named arguments | The source table and its local string are released before the caller checks that the stored key points to the requested bytes. |
| Managed Data | `data.select-keys` and `data.update-vals` retain a present nil and a dynamic string. An absent key remains absent. |
| Local offset | A static callback captures a scalar and the input values remain unchanged. |
| Threaded selection and update | A tracking allocator observes two allocations and two releases for the small inventory, with zero live bytes on return. |
| Returned pipeline | The caller gets the flags and can still use the stock. The intermediate table is released and a string in the request keeps its original owner. |

The allocation measurement starts after building the source. It covers
two eager tables with a nonallocating predicate. The first table reserves
at most the smaller of the source count and request count as its capacity
hint. A miss still costs a lookup. For a single query, `(get m k fallback)`
avoids constructing either table.

## Folding a merged table

Seven additional [cases](main.kvist) check the
[merge and fold example](../../../docs/packages.md#combining-and-folding-native-maps).
They cover zero on either side of a collision, empty and disjoint
inputs, source aliasing, a record accumulator, a callback with captures,
distinct backing allocations for equal keys, and agreement with Data.
A tracking allocator observes zero allocations in a scalar fold of a
prebuilt table. The callback counts bytes in each key and adds three
times the value. The merge itself needs a new table.

A direct `(reduce-kv step 0 (merge-with combine a b))` exposed a gap
in temporary cleanup. The previous compiler asked for a binding even
when the fold just iterated over the table. The [regression tests](../../../tests/compiler_native_map_helpers_test.odin)
check one release after iteration, rejection of opaque uses and a
same-size edit to an imported consumer. This proof requires plain
values, plain or string keys and a scalar result. The map parameter
must be used only for direct iteration by value.

## Lifetime boundaries

The native helpers copy descriptors. Use a separate ownership plan for
allocated keys or callback results, and use the Data functions for managed
maps. Neither helper clones string bytes or recursively deletes entries.

In `copy-counters`, `:defer` releases the local source. The caller receives
an independent table of plain records. The compiler checks that the call
returns an owned map and that both its key and value are plain after type
substitution. The same proof applies to `update-vals`. A table containing
views still needs an owner for the storage behind each descriptor.

For string keys and plain values, the compiler can follow the iterated
key through a simple table-building loop and single-expression wrappers.
The [intersection regression](../../../tests/compiler_map_key_origins_test.odin)
reads integer scores from a temporary table but stores keys from a caller's
index. The result can outlive the scores. Swapping the inputs so that the
loop copies the temporary keys is rejected. Named arguments can appear
in either order. The compiler keeps the conservative check for unknown
writes and values that may themselves borrow storage.

## Application comparison

The [Vev selector](vev/README.md) compares membership checks in a live
dependency graph with a reusable path index built in one loop or through
both core procedures. It checks the exact suite order and measures the
cost of the intermediate map separately from graph discovery.

The [Ro Next projection](profiles/README.md) compares callback arguments,
visit order and key lifetimes for native and managed catalogs. In the
application, building an index once reduced actor visits from 136 to
16 for 16 profiles, at a cost of 960 additional peak bytes.
