# Preview or approve an invoice

Vev previews an invoice or an account transfer before committing it.
Both commands take a preview flag and a receipt string. The caller
passes `true ""` to request a preview, so the type also permits a
preview with a receipt. Only an approval should carry one.

This [patch](request.patch) tries the alternative suggested by the Vev
team on 30 December 2026. It changes the two CLI handlers and their
callers in a temporary archive of Vev `2eccc472`.

```clojure
(defstruct- Preview [])
(defunion- Request [preview: Preview approve: string])
(def- preview-request (Request :preview (Preview)))
(defenum- Action [Stale Preview Publish])

(defn- decide [request: Request expected: string] -> Action
  (match request
    (Request :preview _) Action.Preview
    (Request :approve token) (if (= token expected) Action.Publish Action.Stale)
    _ Action.Stale))
```

The approval carries the submitted text, borrowed until the decision.
Each handler computes a nonempty expected receipt from its operation,
revision and arguments. The empty union means no request. It must never
act as a preview or an approval.

## Reproduce

Run from Kvist with Git, Python 3, Bash, tar and Odin available.
The [driver](verify.py) reads Vev from local Git history. It leaves
the working checkout and compiler pin untouched.

```sh
python3 -Bu experiments/functional-vev/requests/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

With standard Kvist `423c28e0`, both versions pass Vev's original
process checks in debug and optimized builds. They cover stale and
cross-operation receipts, history across ownership transfers and
reopening the journal in fresh processes. The driver also passes an
explicit empty argument to each command. Both report `Stale`, exit
with code 1 and leave the journal byte-identical. The known file
handle warning at `durable/pages/read.kvist:52` remains.

Two additional [tracked tests](checks.kvist) run in the modified CLI
package in each build. They call the same private functions as the CLI.
Classifying the empty union, empty receipt, stale receipt, preview and
exact approval takes zero allocations through the tracked allocator.
The matching strings have distinct buffers. The second test verifies
that refusals and previews preserve the session. Approving a transfer
invalidates the prior invoice receipt. Reissuing with a fresh receipt
records the new owner's email. Both handlers call the same procedure,
whose generated Odin has one native switch.

## Cost and recommendation

The CLI grows from 158 to 169 nonblank, noncomment lines. The two
signatures each lose a parameter. The call site chooses one value.

```clojure
(if (= n 4) preview-request (Request :approve args[4]))
```

Use this when several operations share a decision and an invalid
combination would matter. Keep the sequential checks in `b.transfer`.
That procedure validates schema, ownership and recipient data in order.
A union there would only repackage errors already handled at each step.

A variant with no payload could remove the empty `Preview` record and
shorten its construction and pattern. Today the private `def-` confines
that construction to one line. Keep the ordinary union representation
until more cases justify new syntax. In particular, preserving a distinct
empty union matters more here than saving a marker declaration.
