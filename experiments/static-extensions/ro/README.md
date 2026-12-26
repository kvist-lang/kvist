# Ro client compatibility

The [offline check](verify.py) reads the local Git object for Ro
`d7862505` into a temporary directory. It creates the two build inputs
for the installer, compiles the complete native client and compares
generated Odin and diagnostics byte for byte. Each compiler uses a
separate empty cache. The verifier never starts Ro, runs its setup
scripts or opens a personal database. It uses no live services.

```sh
python3 -B experiments/static-extensions/ro/verify.py --quick
python3 -B experiments/static-extensions/ro/verify.py --link
```

The defaults expect `~/Projects/ro/ro-agent-ops` and
`~/Projects/temporal-sdk-odin`. Use `--repo` and `--sdk` for other
locations. The SDK is read from the local directory. The tested revision
was `b081ec75`. The optional macOS link step uses the existing native
archives in the Ro checkout's `.deps/ro-link`, including the Temporal
bridge. It performs a development build with no installation.
Pass `--default` and `--experimental` to reuse two local Kvist binaries.

## What the check covers

- Each mode runs 36 upstream suites with 266 tests. The allowlist omits
  the alert routing configuration, native runtime and IPC wait suites.
  The quick version limits this to the 15 work-list and service-health
  tests. These upstream suites run with their ordinary allocator setup.
- Two additional [tracked tests](selection.kvist) exercise actual list
  selection and service lookups. They check order, a closed record with
  local changes, filtering, empty input, duplicate keys and missing keys.
- A separate macro probe embeds each original UTF-8 document with
  `read-file` and checks the resulting bytes. This covers the files that
  the upstream build encodes as Base64. The upstream build stays intact.
- The experimental trial replaces a work-list loop with `keep` and two
  first-match loops with `find` in the temporary copy. The verifier
  recompiles the client and repeats the 15 upstream and two tracked tests.
  This checks compatibility and selection semantics. It does not compare
  allocation costs or imply a change to Ro's own source.

The unmodified client produces 1,069,762 bytes of Odin and the same two
KVO004 warnings in both modes. Both are in the CRM helper where `title`
and `text` are replaced after concatenation. The trial produces 1,132,867
bytes and retains those two warnings. The added size warrants checking
which collection helpers survive linking in a larger program.
