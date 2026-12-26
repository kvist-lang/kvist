# Compatibility with Kimen and Vev

The [offline verifier](verify.py) reads pinned Git objects from two
local repositories. It copies only Kvist sources and Odin sidecars to a
temporary directory. It builds both compiler modes and compares the
applications' behavior and ownership diagnostics. Run from the Kvist root
on a system with Odin and a system SQLite library.

```sh
python3 -B experiments/static-extensions/applications/verify.py --repos ..
```

Use `--app kimen` or `--app vev` for one application. With existing
compilers from this checkout, add `--default /path/to/kvist` and
`--experimental /path/to/kvist-exp`. The Vev check compiles the database
engine several times and may take several minutes.

## Kimen

Revision `c6d41d3` parses synthetic mapping files in a private directory.
Only `map lint` runs. The binary receives a temporary home with no inherited
vault settings or credentials. The verifier checks exit code, standard
output and standard error for valid and malformed records and duplicate
stdin mappings, including strict mode with the flag in either position.

After the unchanged application passes in both modes, the experimental
compiler builds a copy with [arg-flag?](arg-flag.kvist) using a captured
predicate and the automatic `find` operation. The verifier checks the
generated specialization and replays the same five cases.

## Vev

Revision `2dce405c` runs a transaction, a Datalog query, a pull and an info
request through the CLI. Each mode uses a fresh SQLite database. Subsequent
commands reopen the same file. The test compares persisted results and
metadata across modes. Both compilers run all 12 upstream tests in
`managed_ownership_test.kvist` with memory tracking.

Two [additional tests](relations.kvist) use the experimental core. A
relation created from temporary Data exposes a slice owned by Vev's
`Query-Input`. The test selects the first column with `keep-indexed`,
sums the ids, checks a string cell and invokes Vev's own cleanup.
The verifier rejects KVO005 for that full slice. Returning the record
disarms automatic cleanup of the original `flat` buffer. A partial slice
or an explicitly deferred owner still requires lifetime checking. A
nested pull pattern exercises `map` with a field selector and `find`
with a predicate. The owner outlives all reads in both tests.

The applications already produce conservative ownership warnings.
The verifier reports counts and rejects additional diagnostics relative
to the default compiler for the same source. The two experimental examples
must also fit within their respective upstream warning sets.
