# Borrowing a station label

[The reader](main.kvist) returns a station's label and a presence flag.
Station zero can have an empty label. Only an absent station needs a
fallback.

```clojure
(or-else (label-at station id) other)
```

Keep both strings alive while using the result. The first test allocates
both inputs before measuring the lookup. It checks that the result points
into the selected buffer, that a fallback procedure runs once across two
hits and one miss, and that the reads allocate nothing through
`context.allocator`.

When the label must outlive both sources, make a copy before leaving
their scope.

```clojure
(let [name (strings.clone "Bryggen") :defer
      other (strings.clone "Away") :defer
      selected (or-else (label-at (Station 0 name) id) other)]
  (strings.clone selected))
```

The second test counts the two source allocations and one copy on each
path. After the function returns, only the copy remains live, seven bytes
on a hit or four on a miss. The caller uses `:defer` to release the copy.
The test checks for zero live bytes after each call.

Run from the repository root.

```sh
./kvist test experiments/collection-contracts/text/main.kvist --track-memory --ownership-audit
```

## Change only the reader

The [compile-only check](verify.py) gives a reader two possible sources.
The caller deletes the first and then uses the selected string. Never
run that generated program. The question is whether the compiler warns
at the read when the reader returns `a` and stops warning when it
returns `b`. The imported file keeps its size and modification time.

```sh
python3 -Bu experiments/collection-contracts/text/verify.py --compiler ./kvist
```

For the sequence `a a b b a`, a concrete reader and the same reader
with a type parameter both produce `1 1 0 0 1` occurrences of KVO005.
Both flat and package compilation follow the change and restoration.
A separate case passes the reader as a static procedure argument.

```clojure
(defn relay [$f: (fn [a: string b: string hit: bool] -> [v: string ok: bool])
             a: string b: string hit: bool other: string] -> string
  (or-else (f a b hit) other))
```

The audit follows the selected named reader through a forwarder and
also considers the fallback. The third runtime test checks buffer
identity and zero allocations during the read. A separate copy survives
both owners on a hit and a miss. The compiler rejects a reader that
can discard an owned string, a temporary owned input and a freshly
allocated fallback. See the [negative tests](../../../tests/compiler_static_text_readers_test.odin).

A fourth case uses an ordinary overload. A `Title` selects the text
reader and a `Cost` selects the integer reader. The text can come from
`a` or `b`. Changing only the selected implementation changes which
input must remain live. All four cases must give `1 1 0 0 1` in both
compilation modes. The [struct key tests](../../../tests/compiler_optional_text_test.odin)
also check destructuring, `try` and a separate fallback owner.
