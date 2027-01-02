# Conditional checks before an invoice write

Run from the Kvist root with Odin on `PATH` and a Vev checkout that
contains `f70d79f96329885cf381e606d22d696701fc221d`.

```sh
python3 -Bu experiments/functional-vev/conditional-writes/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) extracts Vev's invoice application and functional
packages with `git archive`. It defaults to `src/kvist` for the library.
Supply `--library` when using a separate installation.

The [caller](main.kvist) allows up to 60 payment days and requires a
stored value before clearing it. It asks Vev for the current value first.
Both validation helpers return their incoming `db` unchanged and a boolean.
The driver compares [a binding in each branch](branch-local.kvist.in)
with one binding around the conditional, then calls the original
`billing.edit-days` on approval.

Both builds run with memory tracking, including Odin `-o:speed` on the
generated source. The tests write an explicit zero, clear it, reject a
second clear and reject a 61-day term that billing itself would accept.
Refusals must return the original revision. A second test retains the
two edited revisions with `v.retain-recent`, closes the writing owner,
reads both revisions through the new owner and closes it.

## Publishing a new revision

The default command also compiles two changes to `billing.edit-days` in
the temporary archive. It checks each rejection with the branch-local
caller so the validation step cannot mask a failure in billing.

* [The direct conditional](publish.kvist.in) uses Vev's overloaded
  `f.dissoc` and `f.assoc`. Conditional destructuring currently requires
  known result signatures for those calls.
* [Typed helpers](typed.kvist.in) supply those signatures. A successful
  write can publish a new revision in the owner's chain, so the returned
  handle can differ from the input. The compiler must reject the shared
  binding until it can establish the lifetime of that result.

Unexpected acceptance fails the default check and identifies the variant.

## Publishing with lifetime contracts

Build the compiler with the external owner experiment enabled and pass
`--contracts` to the driver.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTERNAL_OWNERS=true -out:"$work/kvist"
python3 -Bu experiments/functional-vev/conditional-writes/verify.py \
  --vev ~/Projects/vev --compiler "$work/kvist" --contracts
```

The driver adds the [five Vev lifetime declarations](../external-owners/README.md#opt-in-lifetime-contracts)
to the temporary archive. The invoice helpers and caller carry no
lifetime annotations. Both publication variants must now pass the two
tracked tests in debug and optimized builds using the shared validation
binding. The retained copies must remain readable after the writer closes.

For each variant the driver also compiles the retention test with a
`v.basis` read of `written` or `cleared` immediately before or after
closing the writer. Each live read must compile cleanly. Each expired
read must produce exactly one KVO005 on the inserted line. The driver
never runs these modified tests or changes the Vev checkout.
