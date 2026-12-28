# P73. Choose a value and write it

The [report](report/report.kvist) uses the existing comparison and printing
protocols. It knows nothing about versions or release channels.

```clojure
(defn write-later [a: (ops.Comparable $T) b: T dst: io.Writer] -> out.Result
  (out.print-to (ops.later a b) dst))
```

The first parameter introduces `T`. Both candidates have that type.
The call to `later` picks the greater value and prefers the first on
a tie. Its concrete result tells the compiler which implementation of
`print-to` to use. The writer still decides where the bytes go.

The [tests](main.kvist) run this directly and through another generic
function. Comparing versions picks `1.12.1` over `1.4.0`. For a release,
stability takes priority over the version, so a stable `1.4.0` wins over
a preview of `2.0.0`. The release delegates printing to its version.
Both tests write twice to the same caller-backed builder and check the
reported byte count, error and content.

## What the signature tells the reader

The [application](app/main.kvist) imports two independent adapters. Run
`python3 experiments/core-foundations/verify.py` to compile copies with
different imports. The verifier compares flat and packaged builds with
the cache enabled and disabled.

| Change to the application | Result |
|---|---|
| Import both adapters, in either order | Direct calls to the comparison and printing implementations write `1.12.1` |
| Omit the comparison adapter | The call to `forward` reports `expected Comparable receiver, got Version` |
| Omit the printing adapter | The application call reports `no implementation of print-to for Version`. A note points to `print-to` inside `write-later`. |
| Import a second printing adapter | Duplicate adoption of `Printable` with both locations |

`Comparable` is visible in the signature. The need for `Printable`
becomes visible when the body is specialized. Adding `(out.Printable $T)`
to the second parameter tries to introduce `$T` twice. Using
`(out.Printable T)` there also fails because a protocol parameter must
introduce a variable. Neither spelling is a supported conjunction.

This example needs both capabilities on one type. Making every comparable
type printable would impose a stronger requirement on unrelated consumers.

## P74. Inspect both requirements

With an extension build, run

```sh
kvist lifetimes experiments/core-foundations/combined/app/main.kvist --calls
```

The call to `report.forward` has a direct row and two implementation
rows. Each path ends at a concrete adapter.

| Detail | Declaration |
|---|---|
| `report.forward -> write-later -> ops.later -> Comparable.compare` | `compare-versions` |
| `report.forward -> write-later -> Printable.print-to` | `print-version` |

Removing the printer produces the second path in a diagnostic note.
The application and the library author can each navigate to the
relevant call. The [verifier](../verify.py) checks both file locations
with and without the compilation cache. It also submits the same call
from a selected region in an editor, checks the two JSON diagnostics
and evaluates another expression in the same REPL session.
