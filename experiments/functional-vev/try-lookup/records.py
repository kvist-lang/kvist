"""Check overloaded record readers and error propagation in Vev's collection suite."""

from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check
from transactions.verify import snapshot


VEV = "458ce458b20b6662dd42f284837cf6712996d071"
SUITE = Path("experiments/functional/api-trials/collections/main.kvist")


def main():
    with snapshot(VEV, __doc__, "kvist") as (work, compiler, env):
        suite = work / SUITE
        with suite.open("a") as output:
            output.write("\n" + (HERE / "records.kvist").read_text())
        check(work, env, compiler, SUITE, "records", 20)


if __name__ == "__main__":
    main()
