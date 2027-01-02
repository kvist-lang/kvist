"""Check overloaded record readers and error propagation in Vev's collection suite."""

from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check
from transactions.verify import snapshot


VEV = "43e9cd1d254adc19fb5f2f8908b4cb35314d68b6"
SUITE = Path("experiments/functional/api-trials/collections/main.kvist")


def main():
    with snapshot(VEV, __doc__, "kvist") as (work, compiler, env):
        suite = work / SUITE
        with suite.open("a") as output:
            output.write("\n" + (HERE / "records.kvist").read_text())
        check(work, env, compiler, SUITE, "records", 13)


if __name__ == "__main__":
    main()
