"""Replay Vev's transaction tests with an existing transaction as the into seed."""

from verify import HERE, SUITE, check, snapshot


VEV = "12632baefdfff5c0b140f4a076ba2f0cfa7c1097"


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        path = work / SUITE
        original = path.read_text()
        check(work, compiler, env, "Original")
        path.write_text(original + "\n" + (HERE / "seeded.kvist.in").read_text())
        check(work, compiler, env, "Seeded transactions", count=9)
        path.write_text(original)
        check(work, compiler, env, "Restored original")


if __name__ == "__main__":
    main()
