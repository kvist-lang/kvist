# Does a selected reader preserve the text owner?

Standard Kvist accepts a borrowed or static string in the first
associated slot of a pair ending in `bool`. The selected procedure
must prove the origin on every path. Keep any owner alive while the
result is in use. Run the comparison from the repository root.

```sh
python3 -Bu experiments/core-foundations/lookup/text/verify.py
```

The [driver](verify.py) builds the standard compiler in a temporary
directory. Pass `--compiler ./kvist` to check an existing executable.
It compiles the unsafe examples for diagnostics and runs only the
safe tests.

## The receiver determines the type

The [two readers](model/model.kvist) have the same inputs. A `Cost`
returns an integer. A `Title` returns bytes from one of two strings
supplied by the caller. Both readers participate in an ordinary overload
and implement the same protocol.

```clojure
(defprotocol Field
  (read-field [key: $Self a: string b: string hit: bool]
    -> [v: (result Self) ok: bool]))

(defn relay [key: (Field $K $V) a: string b: string hit: bool fallback: V] -> V
  (or-else (read-field key a b hit) fallback))
```

The dependency walk uses the same specialization as code generation.
That gives each receiver its concrete adapter and keeps a stable identity
for recursive calls. The analysis tracks the first result, including the
fallback on a miss. A caller retaining only the boolean has no dependency
on the text. The protocol and constrained call
remain positional. A concrete forwarding function exposes named
arguments in both versions.

## Change the implementation and keep its signature

The driver generates twelve compile-only probes. Each calls one of the
two APIs, deletes `s`, then uses the returned string. Five pairs supply
`s` as `a` through destructuring, `try`, `or-else`, a wrapper and a named
call. The last pair supplies `s` as the fallback on a miss. Only the safe
[memory tests](main.kvist) execute.

| Title returns | Package cache | KVO005 in flat output | KVO005 in packaged output |
| --- | --- | ---: | ---: |
| `a` | miss | 12 | 12 |
| `a` | hit | 12 | 12 |
| `b` | miss | 2 | 2 |
| `b` | hit | 2 | 2 |
| `a` | hit | 12 | 12 |

The two persistent warnings belong to the fallback. The script checks
the exact use sites, `lifetimes --locals`, `lifetimes --calls` and the
absence of `delete(v)`. It preserves size and modification time across
the adapter edit. The tracked tests verify buffer identity on hit and
miss, zero allocations during the reads and a retained copy after all
three owners have been released.

## Follow the field through a wrapper

The second set uses two independently allocated strings. The adapter
returns one of them, with the same signature for both builds.

```clojure
(defstruct Caption [left: string right: string])

(defn read-caption [key: Caption a: string b: string hit: bool]
  -> [v: string ok: bool]
  (return key.left hit))
```

A mask of input positions can identify `key` but loses the choice of
field. Previously a named key could implicate both fields and an inline
constructor neither. The standard dependency walk now carries a
projection through a copied record and translates it back to the
initializer when a wrapper constructs another record. The selected
receiver supplies the concrete record type before this walk.

For each adapter edit the driver compiles 48 unsafe probes in each
mode. The first 40 cover two APIs, five ways to call them, bound and
inline keys and the choice of which string to delete. Eight more pass
an alias, swap fields, reconstruct the record from separate arguments
or use the right field as a fallback.

| Selected field | Package cache | KVO005 in each mode | KVO003 in each mode |
| --- | --- | ---: | ---: |
| left | miss | 25 | 28 |
| left | hit | 25 | 28 |
| right | miss | 24 | 28 |
| right | hit | 24 | 28 |
| left | hit | 25 | 28 |

The extra KVO005 for the left reader comes from the right fallback.
When the reader also returns the right field the two sources coincide.
Each of the 28 bound keys takes ownership of both strings. Deleting
either local after that transfer is KVO003. An inline key lends its
fields to a proven reader, leaving cleanup with the two original owners.
The driver checks exact locations, both inspection commands, the
absence of result cleanup and the presence of both named field cleanups.

The four safe tests run separately for each selected field. They cover
hit and miss buffer identity, zero allocations while reading, cleanup of
a named record and automatic cleanup when the record exists only as a
call argument. See the [standard memory tests](../../../collection-contracts/text/main.kvist)
for the same rule with a direct reader and a conditional return.

## Where the proof stops

The contract accepts literals, direct string inputs and a single known
borrowed string field. It rejects a changed descriptor, a fresh
allocation, unknown storage and a choice between two different fields
inside the adapter. That last restriction is narrower than the
analysis of a wrapper's fallback, which is an explicit second input.
It only examines the first result of a pair ending in `bool`.

This check does not prove the lifetime of text read through an opaque
handle, an escaping callback or arbitrary mutation through another alias.
Keep a concrete reader with an explicit lifetime contract for those
cases. Use an owned copy when the caller must outlive the original.
