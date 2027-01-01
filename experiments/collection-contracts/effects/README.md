# Printing and counting badges

Run from the repository root.

```sh
./kvist test experiments/collection-contracts/effects/main.kvist --track-memory --ownership-audit
```

Each attendee gets two copies. With a quota of three, Ada gets both
copies and Bo gets the first. The same printed badges supply a tally
of the last copy issued to each attendee.

Two helpers update storage through a pointer. Their callers need
different cleanup decisions.

- `number-copy!` forwards a label to `assign!`, which changes only its
  copy number. The labels keep borrowing the original name. The
  `mapcat` step can release each temporary batch, even when the quota
  stops printing halfway through it.
- `remember!` passes the tally to `save!` and returns the same pointer
  to the reducer. Publishing transfers the map to the caller, which
  receives automatic cleanup. Cancelling releases the map in `tally`
  and returns an empty result with a false status.

The tests also distinguish a cancelled job from a published job with
a zero quota. Only the published job is valid.
