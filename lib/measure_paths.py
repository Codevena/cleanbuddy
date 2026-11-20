"""Measure NUL-framed directory names. Only the parent emits TSV records."""
from concurrent.futures import ThreadPoolExecutor
from itertools import islice
import subprocess
import sys


def measure(path):
    result = subprocess.run([b"/usr/bin/du", b"-sk", path], capture_output=True)
    size, separator, _ = result.stdout.partition(b"\t")
    if separator and size.isdigit():
        return size + b"\t" + path + b"\n"
    return b""


def paths_from(stream):
    remainder = b""
    while True:
        chunk = stream.read1(65536)
        if not chunk:
            return
        paths = (remainder + chunk).split(b"\0")
        remainder = paths.pop()
        yield from paths


def main():
    eligible = (p for p in paths_from(sys.stdin.buffer) if p.startswith(b"/")
                and not any(token in p for token in (b"\t", b"\n", b"..")))
    with ThreadPoolExecutor(max_workers=8) as workers:
        while batch := list(islice(eligible, 32)):
            sys.stdout.buffer.writelines(workers.map(measure, batch))


if __name__ == "__main__":
    main()
