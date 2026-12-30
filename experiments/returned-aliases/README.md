# Reading a returned record

Run from the repository root. Omit `--baseline` for a single compiler.

```sh
python3 -B experiments/returned-aliases/verify.py \
  --compiler ./kvist --baseline /path/to/kvist-at-01def979
```

The [reader](main.kvist) calls `(lookup :hit hit :db db)`. Both exits
return a copy of the same DB record together with a flag. The flag picks
which integer to read through the copy. Only that integer travels back
to the owner, directly or through a profile. Both paths run under memory
tracking on a hit and a miss.

At `01def979` the direct call leads to a definite KVO003. Projecting
the integer out of a profile leads to conservative KVO008 and KVO003.
The local lifetime report counts each call as a deletion. The candidate
reports only the two explicit deletes and no ownership warnings.

The driver also removes both explicit deletes in a temporary copy. The
baseline leaks two arrays on each lookup exit. Only the profile path has
a warning in this version. The candidate emits one deferred delete
per owner and finishes both tests without leaks or invalid frees.

The [controls](invalid/main.kvist) compile without running. One caller
deletes the index through the copy, and another deletes it after a second
return. Both then read freed storage through the original. The remaining
callers store the copy outside the function or pass it to a callback whose
effects are unknown. All four uses of the original must retain KVO003.
With a baseline, the driver also compares the generated Odin for both
entry files byte for byte.

## Passing the result to another reader

The [scan](scan/main.kvist) reduces a subsequent Vev case. Run it
separately to measure the boundary of the current proof.

```sh
./kvist test experiments/returned-aliases/scan/main.kvist --ownership-audit --track-memory
```

`read-index` builds a scan. Its `view.indexes` slice refers to the
input array. The scan owns a cloned label and releases only that
label. Both callers explicitly delete their array after the scan.

| Path | Current observation |
| --- | --- |
| `query` calls `read-index` on the original | No warning |
| `indirect` calls `selected-index`, which passes the lookup result to `read-index` | KVO003 on `second.index` |

Both tests pass under memory tracking. This is a remaining limitation.
Before extending the proof through another function, check that a
helper returning the view, storing it or releasing the source cannot
acquire the same read-only classification. Keep both explicit deletes
in the example so the diagnostic comparison is independent of any
inferred automatic cleanup.
