# Attributes as readers

Vev `2eccc472` pins Kvist `85912456`. Its attribute macro
defines two functions. Given an integer ID, the attribute identifies
a slot for a later write. Given an entity, it reads a value and a status.
The entity type determines which function the transformation needs.

```clojure
(def- recorded-days (keep b.payment-days))
(def- companies (comp (keep a.company) (take 1)))

(transduce recorded-days + 0 rows)
(transduce recorded-days add-term 0 rows)
```

The [driver](verify.py) makes a temporary archive from a local Vev
checkout. Run it with a standard compiler built from this Kvist tree.

```sh
python3 -Bu experiments/functional-vev/attributes/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

1. The latest snapshot already uses the public attribute names. The
   driver reconstructs the older callbacks `b.read-payment-days` and
   `a.read-company` and makes those readers public in a temporary copy.
   It runs the original suite plus [one extra test](summary.kvist).
2. Make the readers private. Direct references must fail. Restore
   `b.payment-days` and `a.company`. The original catalog and the field
   macro must now match the archived files byte for byte.
3. Run the tests again with memory tracking in debug and optimized
   builds. The generated Odin test clients must be byte-identical.
   There are six numeric and three text reader calls in the latest
   snapshot. Imported implementations and visibility metadata are
   outside this comparison.
4. Run the [constructor comparison](decisions.kvist) on the same
   standard compiler, including both optimization settings.

Two of four rows have stored terms totalling 30 days. A stored zero
counts as present. The first company after an absent entity is Syd.
The reducer compares its buffer with the value from a separate lookup.
The four reductions together allocate nothing through the tracked
allocator. All string reads finish before the snapshot closes. The
audit can still report the known KVO008 for a file handle at
`durable/pages/read.kvist:52`.

Pass `--snapshot attributes` or `--snapshot navigation` to run the
previous revisions. They started with explicit readers, so the driver
makes the change in the other direction. Counts are per build.

| Snapshot | Vev | Original | With either reader spelling | With native patterns |
| --- | --- | ---: | ---: | ---: |
| `attributes` | `9cbef5a4` | 19 | 20 | 21 |
| `navigation` | `8fe427a7` | 23 | 24 | 25 |
| `transfers` (default) | `2eccc472` | 30 | 31 | 32 |

Run Vev's own `experiments/functional/check.sh test` with `KVIST_ROOT`
pointing to the Kvist checkout and `KVIST_REVISION_OVERRIDE` set to
the candidate commit to check the unchanged applications.

## Constructor comparison

The driver adds [a local union](decisions.kvist) over two existing
invoice types. Six decisions exercise
zero days, a missing account, 30 days, invalid terms, an empty union
and 14 days. Both forms must give `[0 -1 30 -2 -3 14]`. A counter checks
that each subject expression runs once. The union belongs to this
experiment. Vev can continue using its existing rows and status field.

For this example, a `case` on the payload plus one predicate per arm
is already short. Constructor patterns make the exceptions visible
first. They become more useful in the [nested retry example](../../native-match/typed/constructors/main.kvist)
where the decision needs fields several records down.
