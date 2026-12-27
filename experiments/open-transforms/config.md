# Configuration and state have different lifetimes

The [alarm detector](alarms/alarms.kvist) emits a sample when its value
reaches 8. A second high reading is noise until the signal drops to 3 or
below. The band is fixed for the lifetime of the rule. Each run starts
armed, including the run after an early stop.

```clojure
(import alarms "alarms")

(def alert-band (alarms.Band :reset 3 :trigger 8))
(def crossings (alarms.crossings alert-band))

(defn tick [x: alarms.Sample] -> int x.tick)
(def alert-times (comp crossings (map tick)))

;; Save the samples, or reduce just their timestamps.
(into [dynamic]alarms.Sample crossings xs)
(transduce alert-times + 0 xs)
```

The rule can sit between two ordinary steps. For example, a source of
integer ticks can feed the detector through a map that constructs samples.
A downstream `(take 1)` then stops the source at the first crossing.
[The tests](config.kvist) check the exact number of source pulls.

## When the thresholds come from the application

```clojure
(let [rule (alarms.crossings (read-band (addr calls)))
      times (comp rule (map tick))]
  (println (transduce times + 0 yesterday))
  (println (transduce times + 0 today)))
```

The call to `read-band` runs once at the `let` binding. An existing band
is copied at that same point, so later writes to the original cannot
retune the detector. Each consumer initializes its own detector from
that snapshot. An inline configuration expression runs per use.

## Experimental boundary

The private descriptor still carries one argument. Its type comes from
the sole parameter of the library's `start` function. Kvist must be able
to determine the argument type and verify that it is a plain value.
The check follows nested fields and rejects pointers, slices, strings,
dynamic arrays and `Data`. A separate mutable state can still manage
storage for the duration of a run.

Global rules accept numbers, booleans and fully supplied plain struct
constructors, including nested constructors and named constants made from
these forms. The compiler resolves the constants at the definition so a
local binding with the same name cannot change the rule. Omitting a field
could run a default expression at every consumer. Supply every field or
use `let` for a runtime configuration.

The detector is a library experiment compiled with
`KVIST_EXPERIMENTAL_EXTENSIONS`. It uses ordinary `def`, `let` and `comp`
at the call site. See the [verification instructions](README.md#run-the-experiment).
