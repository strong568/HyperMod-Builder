#!/usr/bin/env python3
# @zuri1503

import os
import sys
import struct
import urllib.request
import urllib.error
import zipfile
import threading
import time
from contextlib import contextmanager
from typing import IO, Generator, Dict, Any, Optional

_CHUNK_SIZE = 128 * 1024 * 1024
_GIB = 1024**3
_REQUEST_TIMEOUT = 30
_SPINNER = [".  ", ".. ", "..."]
_PAYLOAD_MAGIC = b"CrAU"


class RemoteZipFile:
    __slots__ = ("url", "size", "pos", "_timeout")

    def __init__(self, url: str, timeout: int = _REQUEST_TIMEOUT) -> None:
        self.url = url
        self._timeout = timeout
        req = urllib.request.Request(url, method="HEAD")
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            self.size = int(resp.headers.get("Content-Length", 0))
        self.pos = 0

    def read(self, size: int = -1) -> bytes:
        if size == -1:
            size = self.size - self.pos
        if size <= 0:
            return b""
        end = min(self.pos + size - 1, self.size - 1)
        req = urllib.request.Request(self.url)
        req.add_header("Range", f"bytes={self.pos}-{end}")
        with urllib.request.urlopen(req, timeout=self._timeout) as resp:
            data = resp.read()
        self.pos += len(data)
        return data

    def seek(self, offset: int, whence: int = 0) -> int:
        if whence == 0:
            self.pos = offset
        elif whence == 1:
            self.pos += offset
        elif whence == 2:
            self.pos = self.size + offset
        return self.pos

    def tell(self) -> int:
        return self.pos

    def seekable(self) -> bool:
        return True


class ProtoReader:
    def __init__(self, data: bytes):
        self.data = data
        self.offset = 0
        self.length = len(data)

    def eof(self) -> bool:
        return self.offset >= self.length

    def read_varint(self) -> int:
        result = 0
        shift = 0
        while self.offset < self.length:
            b = self.data[self.offset]
            self.offset += 1
            result |= (b & 0x7F) << shift
            if not (b & 0x80):
                break
            shift += 7
        return result

    def read_bool(self) -> bool:
        return self.read_varint() != 0

    def read_tag(self):
        if self.eof():
            return None, None
        key = self.read_varint()
        field_num = key >> 3
        wire_type = key & 7
        return field_num, wire_type

    def skip_wire_type(self, wire_type: int):
        if wire_type == 0:
            self.read_varint()
        elif wire_type == 1:
            self.offset += 8
        elif wire_type == 2:
            length = self.read_varint()
            self.offset += length
        elif wire_type == 5:
            self.offset += 4
        else:
            raise ValueError(f"Unsupported wire type: {wire_type}")

    def read_bytes(self) -> bytes:
        length = self.read_varint()
        data = self.data[self.offset : self.offset + length]
        self.offset += length
        return data


def extract_manifest_info(manifest_bytes: bytes) -> Optional[Dict[str, Any]]:
    reader = ProtoReader(manifest_bytes)
    dpm_bytes = None

    while not reader.eof():
        field_num, wire_type = reader.read_tag()
        if field_num == 15 and wire_type == 2:
            dpm_bytes = reader.read_bytes()
            break
        elif field_num is not None:
            reader.skip_wire_type(wire_type)

    if not dpm_bytes:
        return None

    dpm_reader = ProtoReader(dpm_bytes)
    snapshot_enabled = False
    vabc_enabled = False
    raw_groups = []

    while not dpm_reader.eof():
        field_num, wire_type = dpm_reader.read_tag()
        if field_num == 1 and wire_type == 2:
            raw_groups.append(dpm_reader.read_bytes())
        elif field_num == 2 and wire_type == 0:
            snapshot_enabled = dpm_reader.read_bool()
        elif field_num == 3 and wire_type == 0:
            vabc_enabled = dpm_reader.read_bool()
        elif field_num is not None:
            dpm_reader.skip_wire_type(wire_type)

    parsed_groups = []
    for g_bytes in raw_groups:
        g_reader = ProtoReader(g_bytes)
        name = ""
        size = 0
        partitions = []

        while not g_reader.eof():
            field_num, wire_type = g_reader.read_tag()
            if field_num == 1 and wire_type == 2:
                name = g_reader.read_bytes().decode("utf-8")
            elif field_num == 2 and wire_type == 0:
                size = g_reader.read_varint()
            elif field_num == 3 and wire_type == 2:
                partitions.append(g_reader.read_bytes().decode("utf-8"))
            elif field_num is not None:
                g_reader.skip_wire_type(wire_type)

        parsed_groups.append(
            {"name": name, "size": size, "partition_names": partitions}
        )

    return {
        "snapshot_enabled": snapshot_enabled,
        "vabc_enabled": vabc_enabled,
        "groups": parsed_groups,
    }


@contextmanager
def loading_animation(message: str = "Reading payload.bin") -> Generator:
    stop = threading.Event()

    def _spin() -> None:
        for idx in range(10**9):
            if stop.is_set():
                break
            sys.stdout.write(f"\r{message} {_SPINNER[idx % 3]}")
            sys.stdout.flush()
            time.sleep(0.3)
        sys.stdout.write("\r" + " " * (len(message) + 10) + "\r")
        sys.stdout.flush()

    thread = threading.Thread(target=_spin, daemon=True)
    thread.start()
    try:
        yield
    finally:
        stop.set()
        thread.join()


def print_manifest(info: Optional[Dict[str, Any]]) -> None:
    ota_type = "A/B"
    if info:
        if info.get("vabc_enabled", False):
            ota_type = "Virtual A/B Compression"
        elif info.get("snapshot_enabled", False):
            ota_type = "Virtual A/B"

    print(f"\nArchitecture:\n> {ota_type}")

    if not info:
        print("\nDynamic Partition Metadata Not Found")
        return

    groups = info.get("groups", [])
    for i, g in enumerate(groups):
        physical_size = round(g["size"] / _CHUNK_SIZE) * _CHUNK_SIZE
        print(f"\nGroup:\n> {g['name']}")
        print(f"\nSize:\n> {physical_size / _GIB:.2f}GB ({physical_size})")
        if g["partition_names"]:
            print(f"\nPartitions:\n> " + "\n> ".join(g["partition_names"]) + "\n")
        if i < len(groups) - 1:
            print()


def parse_payload_file(f: IO[bytes]) -> bytes:
    if f.read(4) != _PAYLOAD_MAGIC:
        raise ValueError("Invalid payload.bin: bad magic bytes")
    version = struct.unpack(">Q", f.read(8))[0]
    manifest_size = struct.unpack(">Q", f.read(8))[0]
    if version == 2:
        f.read(4)
    return f.read(manifest_size)


def _process_url(url: str) -> bytes:
    remote = RemoteZipFile(url)
    with zipfile.ZipFile(remote) as zf:
        if "payload.bin" not in zf.namelist():
            raise ValueError("payload.bin not found in remote zip")
        with zf.open("payload.bin") as f:
            return parse_payload_file(f)


def _process_local(path: str) -> bytes:
    if not os.path.exists(path):
        raise FileNotFoundError(f"File not found: {path}")
    if path.endswith(".zip"):
        with zipfile.ZipFile(path) as zf:
            if "payload.bin" not in zf.namelist():
                raise ValueError("payload.bin not found in zip")
            with zf.open("payload.bin") as f:
                return parse_payload_file(f)
    with open(path, "rb") as f:
        return parse_payload_file(f)


def main() -> None:
    if len(sys.argv) < 2:
        print(
            f"Usage: python {os.path.basename(sys.argv[0])} <payload.bin|ota.zip|URL>"
        )
        sys.exit(1)

    target = sys.argv[1]
    processor = (
        _process_url if target.startswith(("http://", "https://")) else _process_local
    )

    try:
        with loading_animation():
            raw_manifest = processor(target)
            info = extract_manifest_info(raw_manifest)
        print_manifest(info)
    except (OSError, ValueError, urllib.error.URLError) as e:
        print(f"\nError: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
