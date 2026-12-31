# Typed attributes as callables

The [users package](users/users.kvist) declares `email` once as a value.
The [client](main.kvist) can pass it to an explicit reader or call it
directly. Both reads return a string and a status.

```clojure
(let [[address status] (u.email user)
      [stored known] (u.read-text u.email user)]
  (and (= address stored) (= status known)))
```

The tests distinguish stored `""` and `0` from missing values. An unknown
attribute of the same type returns `.Schema`. A scalar predicate works
as `(filter u.active? users)`. To map addresses, the client explicitly
chooses a label for missing values and keeps stored empty strings.

Run from the Kvist root with a standard compiler built from this tree.

```sh
KVIST_ROOT="$PWD/src/kvist" ./kvist test experiments/callable/main.kvist --track-memory --ownership-audit
```

## Optional replay on Vev

```sh
python3 -Bu experiments/callable/vev/verify.py --vev ~/Projects/vev --compiler ./kvist
```

The [driver](vev/verify.py) exports Vev `b2bb9c61` from local Git into a
temporary directory. It runs the eight existing named attribute tests,
then adds [two forwarding methods](vev/named.kvist.in) and
[one consumer test](vev/attributes.kvist.in) in that directory. A third
run removes those methods and registers [private readers](vev/entry.kvist.in)
in the entry package. The consumer is unchanged. The package that exports
`u.email` cannot refer back to the entry package's private reader.
All three runs use the original declarations, catalog, readers and storage.

The same `u.email` value works in a write, a unique lookup, an explicit
`get` and a direct call. Stored `false` and empty text have status `.Ok`
in the edited entity and `.Missing` in the original. The replay also
checks an undeclared field (`.Schema`) and a reserved entity ID
(`.Invalid`). All runs track memory and allow the existing KVO008
warning for the file handle in Vev's `durable/pages/read.kvist:53`.

### Vev's own adapter

Vev `0f284fcd` adds an independent adapter and invoice queries. On
31 December 2026 the standard Kvist compiler at `b0711f5e` passed all
36 tests in that revision's six API suites with memory tracking. The
only ownership warning was the same page handle. This check uses the
full Vev archive because the edit suite imports the invoicing example.

```sh
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  git -C ~/Projects/vev archive 0f284fcd | tar -xf - -C "$work"
  export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
  for suite in callable attributes collections edits identity reads
  do
    ./kvist test "$work/experiments/functional/api-trials/$suite/main.kvist" \
      --track-memory --ownership-audit
  done
)
```
