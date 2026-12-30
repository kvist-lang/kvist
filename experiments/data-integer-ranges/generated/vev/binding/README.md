# Who owns the tuple candidates?

In Vev's `src/vev/query_input.kvist:268`, `bind-input-pattern` builds
a tuple one element at a time. The [plain-buffer reduction](../README.md#a-remaining-warning-about-the-final-work-array)
shows why `current` needs a final delete. A real `Binding` also owns
an array of variable bindings. Releasing the outer array leaves the
superseded rows' arrays behind.

Run from the Kvist root with a local Vev repository containing commit
`2dce405cecddb41ad7b87f5dd9276ca31c97fc1e`.

```sh
python3 experiments/data-integer-ranges/generated/vev/binding/verify.py \
  --compiler ./kvist --vev ~/Projects/vev
```

The driver extracts `src/vev` with `git archive` and edits only a temporary
copy. Each run imports the real library and runs the same [five tests](main.kvist)
with `--ownership-audit --track-memory`. The first two runs must reproduce
the expected memory failures. The last must pass.

## What each delete releases

| Test | Original leaks | Also delete final array | Also release old rows |
| --- | ---: | ---: | ---: |
| Empty tuple | 1 | 0 | 0 |
| One new variable | 2 | 1 | 0 |
| Two new variables | 3 | 2 | 0 |
| Conflict with an existing variable | 1 | 1 | 0 |
| Mismatched tuple width | 0 | 0 | 0 |

The three successful matches each lose one 320-byte outer buffer on
macOS arm64. The conflict produces no rows, so its final buffer never
grows. A width mismatch skips the tuple loop entirely. No run reported
a bad free. Adding the final delete removes only KVO002 at 268:22.
Releasing the old rows clears four more leaks without changing any
warning. The tracker attributes three of those allocations to
`clone-binding` and one to growth in `binding-store!`.

The two calls have deliberately different jobs. In the temporary
copy, the end of the tuple branch reads as follows.

```clojure
;; Inside the loop, after producing next-current.
(delete-bindings-shallow current)
(set! current next-current)

;; After the loop, the returned rows take over the items arrays.
(for [candidate current]
  (arr.push! out candidate))
(delete current)
```

- `clone-binding` in `query_relation.kvist` copies the variable array.
  `binding-with-value` in `query_resident_clause.kvist` starts each new
  candidate with such a copy. Superseded candidates still own their
  old arrays. Vev's `delete-bindings-shallow` releases those arrays
  and the outer buffer, leaving the values inside them alone.
- Generated Odin already releases the outer `bound` buffer after copying
  its rows to `next-current`. In the variable branch it releases
  `next.items` on a rejected match. The conflict's remaining leak
  belongs to the old candidate.
- After the last loop, `out` holds the surviving rows' array descriptors.
  A plain `delete` releases only the final outer buffer. The caller
  releases the returned rows with `delete-bindings-shallow`.

Each test starts with a populated binding containing a vector. Successful
matches must have a distinct variable array and share the vector's
storage. The test checks the seed again after releasing the results
and frees the vector once. This covers flat tuples with variable
patterns. Nested collections and general payload destruction need
their own checks before applying the edit more broadly.
