#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
from pathlib import Path
import stat
import sys


def pad(stream, size: int) -> None:
    stream.write(b"\0" * ((-size) % 4))


def header(
    inode: int,
    mode: int,
    links: int,
    size: int,
    name_size: int,
) -> bytes:
    fields = (
        inode,
        mode,
        0,
        0,
        links,
        0,
        size,
        0,
        0,
        0,
        0,
        name_size,
        0,
    )
    return b"070701" + b"".join(f"{value:08x}".encode() for value in fields)


def entries(root: Path):
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        relative = path.relative_to(root).as_posix()
        info = path.lstat()
        permissions = stat.S_IMODE(info.st_mode)
        if stat.S_ISDIR(info.st_mode):
            yield relative, stat.S_IFDIR | permissions, 2, b""
        elif stat.S_ISREG(info.st_mode):
            yield relative, stat.S_IFREG | permissions, 1, path.read_bytes()
        elif stat.S_ISLNK(info.st_mode):
            yield relative, stat.S_IFLNK | permissions, 1, os.readlink(path).encode()
        else:
            raise SystemExit(f"unsupported initramfs node: {relative}")


def write(root: Path, output) -> None:
    inode = 1
    for name, mode, links, data in entries(root):
        encoded_name = name.encode() + b"\0"
        output.write(header(inode, mode, links, len(data), len(encoded_name)))
        output.write(encoded_name)
        pad(output, 110 + len(encoded_name))
        output.write(data)
        pad(output, len(data))
        inode += 1
    trailer = b"TRAILER!!!\0"
    output.write(header(inode, 0, 1, 0, len(trailer)))
    output.write(trailer)
    pad(output, 110 + len(trailer))
    pad(output, output.tell())


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if not args.root.is_dir():
        raise SystemExit(f"missing initramfs tree: {args.root}")
    with args.output.open("wb") as stream:
        write(args.root, stream)


if __name__ == "__main__":
    main()
