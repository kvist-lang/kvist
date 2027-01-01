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

The same command also compiles two changes to `billing.edit-days` in
the temporary archive. It checks each rejection with the branch-local
caller so the validation step cannot mask a failure in billing.

* [The direct conditional](publish.kvist.in) uses Vev's overloaded
  `f.dissoc` and `f.assoc`. Conditional destructuring currently requires
  known result signatures for those calls.
* [Typed helpers](typed.kvist.in) supply those signatures. A successful
  write can publish a new revision in the owner's chain, so the returned
  handle can differ from the input. The compiler must reject the shared
  binding until it can establish the lifetime of that result.

Keep the branch-local write in Vev. To retest either publication case
after extending the compiler, rerun the command above. Unexpected
acceptance fails the check and identifies the variant.
