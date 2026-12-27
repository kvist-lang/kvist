# Tail recurrence

The standard compiler accepts [`loop` and `recur`](../../docs/language.md#loop-and-recur).
Run the fixtures from the repository root.

```sh
odin build src/cli/kvist -warnings-as-errors -out:./kvist
./kvist run examples/language/loop.kvist
for suite in basics ordering ownership
do
  ./kvist test "experiments/recur/$suite/main.kvist" --track-memory --ownership-audit || exit 1
done
```

| Suite | Expected behavior |
|---|---|
| [Basics](basics/main.kvist) | Euclid's algorithm uses the old divisor. Initializers see earlier bindings. A nested loop or anonymous function takes its own arguments. Named calls and explicit jumps agree. Shadowed parameters, enum selectors, fixed arrays and named results keep their semantics. |
| [Ordering](ordering/main.kvist) | Two effectful replacements run once in source order. A loop in a middle argument stays between the earlier and later effects. A failed check returns the current progress. Deferred actions unwind in order. |
| [Ownership](ownership/main.kvist) | Swap, grow, replace or return buffers. Fail between a fresh allocation and transfer. Carry, swap and replace checked results. Replace native text, slices and Data without leaks or double frees. |

The [compiler tests](../../tests/compiler_recur_test.odin) check tail position,
arity, obvious type conflicts, duplicate moves, generated control flow and
source spans. [Tooling tests](../../tests/compiler_recur_tooling_test.odin)
check local calls, aliases and macro-generated names. The Odin matrix also
evaluates a standalone loop, explicit recurrence and a million named self
calls in the REPL. The [tail call tests](../../tests/compiler_tail_calls_test.odin)
compare generated code and check that indirect calls, calls with pending
cleanup and calls outside tail position keep their frames.

## Small-stack check

On a 64-bit POSIX host, compile the [sum probe](stack/main.kvist) without
optimization and apply a 512 KiB stack limit to the resulting program.
All three sums should be `500000500000`. The program uses a native
`int`, so this specific sum needs a 64-bit target.

```sh
work=$(mktemp -d)
./kvist compile experiments/recur/stack/main.kvist -o "$work/main.odin"
odin build "$work/main.odin" -file -o:none -warnings-as-errors -out:"$work/probe"
(ulimit -s 512 && "$work/probe")
```

Inspect `main.odin` for the three native `for` loops. Each iteration ends
with a return or a jump to the next iteration. The bodies of `sum_named`
and `sum_down` are identical. The small-stack run checks this property
independently of optimizer tail-call choices.
