"""Compare the unpack executable with a decoder that reads whole records."""

import argparse
from pathlib import Path
import random
import subprocess


def reference(data):
    payload = bytearray()
    records = 0
    pos = 0
    while pos < len(data):
        length = data[pos]
        pos += 1
        end = pos + length
        if end > len(data):
            record_unit = "record" if records == 1 else "records"
            byte_unit = "byte" if len(payload) == 1 else "bytes"
            message = (f"Truncated after {records} {record_unit}, "
                       f"{len(payload)} {byte_unit}\n")
            return bytes(payload), message.encode(), 1
        payload.extend(data[pos:end])
        records += 1
        pos = end
    return bytes(payload), b"", 0


def frame(payload):
    return bytes([len(payload)]) + payload


def examples():
    yield from (b"", b"\x00", b"\x01", b"\x01A\x01", b"\x02AB\x02C",
                b"\x00\x03C", b"\x01A\x00\x01")

    # Start a new record just before, at and after the cursor's buffer edges.
    largest = frame(bytes(range(255)))
    for pos in (4093, 4094, 4095, 4096, 4097, 8190, 8191, 8192, 8193):
        prefix = b"\x00" * (pos % 2) + b"\x01A" * (pos // 2)
        for suffix in (b"", b"\x02", b"\x02AB", b"\x02B", largest, largest[:-1]):
            yield prefix + suffix

    rng = random.Random(20261228)
    for length in range(256):
        yield frame(rng.randbytes(length))
    for _ in range(320):
        data = b"".join(frame(rng.randbytes(rng.randrange(256)))
                        for _ in range(rng.randrange(12)))
        yield data[:rng.randrange(len(data) + 1)]


def verify(binary):
    for number, data in enumerate(examples(), 1):
        expected, message, status = reference(data)
        result = subprocess.run([binary], input=data, capture_output=True, timeout=10)
        if (result.stdout, result.stderr, result.returncode) != (expected, message, status):
            raise RuntimeError(
                f"case {number} ({len(data)} input bytes) failed\n"
                f"expected {len(expected)} bytes, stderr {message!r}, exit {status}\n"
                f"got {len(result.stdout)} bytes, stderr {result.stderr[:256]!r}, "
                f"exit {result.returncode}"
            )
    print(f"The unpack command matched the reference on {number} inputs.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    verify(parser.parse_args().executable.resolve())
