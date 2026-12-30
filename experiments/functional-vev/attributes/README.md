# Attributes as readers

Vev revision `9cbef5a4` pins Kvist `7d682747`. Its attribute macro
defines two functions. Given an integer ID, the attribute identifies
a slot for a later write. Given an entity, it reads a value and a status.
The entity type determines which function the transformation needs.

```clojure
(def- stored-days (keep b.payment-days))
(def- companies (comp (keep a.company) (take 1)))

(transduce stored-days + 0 rows)
(transduce stored-days add-term 0 rows)
```

The [driver](verify.py) makes a temporary archive from a local Vev
checkout. Run it with a standard compiler built from this Kvist tree.

```sh
python3 -Bu experiments/functional-vev/attributes/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

1. Run the 19 invoice tests and [one more](summary.kvist) with explicit
   `b.read-payment-days` and `a.read-company` inside `keep`.
2. Make the generated readers private. Direct references must fail.
   Replace only the callbacks with `b.payment-days` and `a.company`.
3. Run the same 20 tests again. Each version runs with memory tracking
   in debug and optimized builds. The generated Odin test client must
   be byte-for-byte identical, including five direct numeric reader
   calls and two direct text reader calls. The client uses the same
   directory and filename in both runs. Imported implementations and
   their visibility metadata are outside this comparison.

Two of four rows have stored terms totalling 30 days. A stored zero
counts as present. The first company after an absent entity is Syd.
The reducer compares its buffer with the value from a separate lookup.
The four reductions together allocate nothing through the tracked
allocator. All string reads finish before the snapshot closes. The
audit can still report the known KVO008 for a file handle at
`durable/pages/read.kvist:52`.

Pass `--snapshot navigation` to either command to repeat the comparison
on Vev `8fe427a7`. That revision adds reference navigation and ordered
invoice batches. The expected counts per build are as follows.

| Snapshot | Original tests | With either reader spelling | With constructor comparison |
| --- | ---: | ---: | ---: |
| `attributes` (default) | 19 | 20 | 21 |
| `navigation` | 23 | 24 | 25 |

Both revisions pin the same Kvist baseline. Run Vev's own
`experiments/functional/check.sh test` with `KVIST_ROOT` pointing to the
Kvist checkout and `KVIST_REVISION_OVERRIDE` set to the candidate commit
to cover the unchanged applications independently of these variants.

## An optional constructor comparison

The [fourth compiler](../../native-match/typed/README.md#matching-an-expression)
is a private experiment. Build it under a fresh temporary directory.

```sh
trial=$(mktemp -d)
python3 -B experiments/native-match/typed/verify.py --constructors "$trial"
python3 -Bu experiments/functional-vev/attributes/verify.py \
  --vev ~/Projects/vev --compiler ./kvist --constructors "$trial/candidate"
```

The driver adds [a local union](decisions.kvist) over two existing
invoice types. It runs 21 tests in each build. Six decisions exercise
zero days, a missing account, 30 days, invalid terms, an empty union
and 14 days. Both forms must give `[0 -1 30 -2 -3 14]`. A counter checks
that each subject expression runs once. The union belongs to this
experiment. Vev can continue using its existing rows and status field.

For this example, a `case` on the payload plus one predicate per arm
is already short. Constructor patterns make the exceptions visible
first. They become more useful in the [nested retry example](../../native-match/typed/constructors/main.kvist)
where the decision needs fields several records down.
