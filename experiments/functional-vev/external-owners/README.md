# Invoice revisions and external owners

Run from the Kvist checkout with Odin on `PATH` and a Vev checkout
containing `f70d79f96329885cf381e606d22d696701fc221d`.

```sh
python3 -Bu experiments/functional-vev/external-owners/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

For an installed compiler, add `--library` pointing at its installation
root. The [driver](verify.py) works in a temporary archive of Vev.

The [live tests](main.kvist) run with memory tracking in debug and
optimized builds. An [imported helper](revisions.kvist) passes a database
through unchanged and another helper writes or clears the payment terms.
Both writes advance the revision. The test retains two revisions in a
second owner and closes the writer. It then reads 30 days from the
retained parent and verifies the field is absent in the retained child.

## Where the lifetime comes from

In Vev's `experiments/functional/vev/core.kvist`, `DB` is a distinct
raw pointer. `publish` links a revision into a `Memory` chain and
`close` releases that entire chain. In `edit.kvist`, `retain-recent`
publishes copies into the destination chain. Keeping a copy alive
does not prolong the lifetime of the original handle.

| Handle | Where it came from | Last valid read |
| --- | --- | --- |
| `initial`, `forwarded` | Empty database and an imported alias | Before closing `owner` |
| `written`, `cleared` | The two branches of the imported invoice edit | Before closing `writer`, even after retention |
| `copy`, `prior` | Retained child and its parent from `v.at` | After closing `writer` and before closing `keeper` |

## Compile-only checks

For each handle the driver compiles the same `v.basis` read immediately
before and immediately after the relevant `v.close`. The valid control
must compile cleanly. The driver reports diagnostics on the expired
case or verifies that the generated read follows the close. It never
runs these modified programs.

Kvist `f5589ebe` diagnosed **0 of 6** expired reads with
`--ownership-audit`. The driver reports improvements in that count.
The [conditional write check](../conditional-writes/README.md) separately
tests which handles can leave a shared binding. The identity of a copied
handle alone cannot tell the compiler when its external owner closes.

## Opt-in lifetime contracts

Build a compiler with the external owner experiment enabled. The same
driver accepts `--contracts` to check a copy of the pinned library.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTERNAL_OWNERS=true -out:"$work/kvist"
python3 -Bu experiments/functional-vev/external-owners/verify.py \
  --vev ~/Projects/vev --compiler "$work/kvist" --contracts
```

The driver appends five clauses to declarations inside the temporary
archive. The billing application and imported revision helpers stay
unchanged. For a named return, the first name after `:view` selects the
result slot. The final name identifies the source of its lifetime.

| Vev function | Clause | Effect |
| --- | --- | --- |
| `empty` | `:lifetime [:view memory]` | The returned handle belongs to the supplied memory. |
| `with` | `:lifetime [:view snapshot db]` | The snapshot shares the input database's owner. Older revisions remain live. |
| `retain-recent` | `:lifetime [:view copy memory]` | The retained copy belongs to the destination memory. |
| `at` | `:lifetime [:view snapshot db]` | A historical snapshot inherits the timeline's owner. |
| `close` | `:lifetime [:end memory]` | Existing handles under this owner expire. |

With `--contracts` the driver requires both tracked builds and all six
before-close controls to pass. Each compile-only after-close case must
produce exactly one KVO005 on the inserted read. Running without the
flag continues to measure the unmodified library.

## Conditional writer close

The same `--contracts` command compiles a separate [invoice caller](conditional.kvist).
It opens a revision, retains it in a second owner, then closes the writer
in four different ways. The [imported helper](revisions.kvist) has no
lifetime declaration. Its body calls `v.close` only when its flag is true.

| Operation | Expected KVO005 on a subsequent read of `written` |
| --- | --- |
| Direct `v.close` | Definite |
| Inline `when` | Conservative |
| Inline `if` with a read on the open branch | Conservative after the branches join |
| Imported `r.maybe-close` | Conservative |

Each variant first compiles without the subsequent read. Reading the
original revision before the call or on the open branch must be safe.
The retained copy and a fresh view opened under the writer after the
call must also compile cleanly. The driver then inserts a read of the
original revision after opening that fresh view. Only the inserted
line may produce a warning. These programs are never executed.

## Call reports

The driver also runs `kvist lifetimes FILE --calls` on the live
conditional caller. It matches each checked call by file, line, column
and spelling. Without declarations the report must identify the direct
calls and contain no `view` or `end` rows.

With `--contracts`, both calls to `v.empty` must name `writer` as the
source. The imported `r.edit` may borrow from `db`. The named result
`copy` from `v.retain-recent` must borrow from `keeper`. At the same call
site, replacing `v.close` with `r.maybe-close` must change the report
from a definite to a possible end of the writer's lifetime. The
subsequent KVO005 must reflect that distinction.
