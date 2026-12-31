"""Exercise Vev network decisions with an inline transaction prefix."""

from verify import SUITE, check, snapshot


VEV = "226dafe9a6a689b3cf6d316d4636d6fb3a44c53b"
NETWORK = SUITE.parent.parent / "network/main.kvist"


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        path = work / NETWORK
        original = path.read_text()

        def run(label, source):
            path.write_text(source)
            check(work, compiler, env, label, count=9, suite=NETWORK)

        run("Original network", original)
        begin = original.index("  (let [seed", original.index("(defn close-account"))
        end = original.index("\n\n", begin)
        prefix = original[:begin]
        suffix = original[end:]
        seed = "(v.tx [account a.closed true])"
        eager = ("  (let [changes (->> members (into v.Tx (mapcat deactivate)))]\n"
                 f"    (Decision (into {seed} changes) account.id)))")
        run("Temporary prefix in a record", prefix + eager + suffix)
        # Grouped tx expands to a let whose fresh tail needs cleanup.
        prefix = prefix.replace('u.email "bo@example.org" u.active true]) :defer',
                                'u.email "bo@example.org" u.active true])')
        prefix = prefix.replace("[member.id u.active false]", "[member u.active false]")
        suffix = suffix.replace("[after done] (v.with db decision.tx)",
                                "[after done] (v.with db decision.tx)\n"
                                "        [stale err] (v.with after (slice decision.tx 1))")
        assertion = "(t.is (and (= present .Ok) closed"
        checks = """(t.is (and (= stale after) (= err .Invalid)))
    (t.is (and (= decision.tx[1].subject.kind .Bound) (= decision.tx[2].subject.kind .Bound)
               (= decision.tx[1].subject.source (raw.source db))
               (= decision.tx[2].subject.source (raw.source db))))
    """
        suffix = suffix.replace(assertion, checks + assertion)
        if "[member u.active false]" not in prefix or checks not in suffix or "stale err" not in suffix:
            raise RuntimeError("Unexpected network fixture")
        for label, steps in (
            ("Explicit", f"(into {seed} (mapcat deactivate))"),
            ("Threaded", f"(mapcat deactivate) (into {seed})"),
        ):
            body = f"  (Decision (->> members {steps}) account.id))"
            source = prefix + body + suffix
            run(label, source)
        run("Restored network", original)


if __name__ == "__main__":
    main()
