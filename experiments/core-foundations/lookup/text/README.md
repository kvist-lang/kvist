# Does a selected reader preserve the text owner?

**Private comparison, 30 December 2026.** Standard Kvist still requires
a plain associated value. Use an ordinary overload for a string result.
Run this experiment from the repository root with Python 3, Git and
Odin on the path.

```sh
python3 -Bu experiments/core-foundations/lookup/text/verify.py
```

The [driver](verify.py) verifies the normal rejection, applies a
[patch](reader.patch) to a temporary copy of the compiler and builds
that copy with experimental extensions. Pass `--compiler ./kvist` to use
an existing standard executable for the rejection control. No compiler
switch in the checkout enables the patch.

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

Allowing the declaration alone loses the borrow at `relay`. The trial
specializes the wrapper signature before the dependency walk so the
receiver can select the actual adapter. The normal analysis then follows
its first result and the fallback. The protocol and constrained call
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

## Where the proof stops

The trial accepts literals and direct string inputs. It rejects fresh
allocations, paths that mix an allocation with a borrow, unknown
expressions, reassigned descriptors and projections from records.
It only examines the first result of a pair ending in `bool`.

The field restriction follows a concrete failure. Give a `Caption` a
`text: string` field and return `key.text` from the adapter. Before the
restriction, passing `(Caption s)` to a constrained wrapper preserved
KVO003 at `(delete s)` but lost KVO005 at the later use of the text.
The direct call reported both. An input mask can name the record while
losing the field containing the actual owner. Preserve that projection
across specialization and compare both diagnostics before admitting
this case. The trial also leaves arbitrary wrappers and opaque handle
lifetimes unproven. Keep the standard rejection in place.
