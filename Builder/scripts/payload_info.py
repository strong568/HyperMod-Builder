#!/usr/bin/env python3
# - extended with JSON output & multi-device super calculation

import argparse
import json
import os
import sys
import struct
import urllib.request
import urllib.error
import zipfile
import threading
import time
from contextlib import contextmanager
from typing import IO, Generator, Dict, Any, Optional, List

_ALIGN_64M = 64 * 1024 * 1024
_ALIGN_1M = 1024 * 1024
_META_RESERVE = 4 * 1024 * 1024
_GIB = 1024**3
_REQUEST_TIMEOUT = 30
_SPINNER = [".  ", ".. ", "..."]
_PAYLOAD_MAGIC = b"CrAU"
_HEADERS = {
    "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
}


class RemoteZipFile:
    __slots__ = ("url", "size", "pos", "_timeout")

    def __init__(self, url: str, timeout: int = _REQUEST_TIMEOUT) -> None:
        self.url = url
        self._timeout = timeout
        self.size = 0
        self.pos = 0

        # Thử HEAD trước
        try:
            req = urllib.request.Request(url, headers=_HEADERS, method="HEAD")
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                self.url = resp.geturl()
                self.size = int(resp.headers.get("Content-Length", 0))
        except (urllib.error.URLError, ValueError):
            self.size = 0

        # Fallback sang GET Range: bytes=0-0 nếu server chặn HEAD hoặc không trả Content-Length
        if self.size <= 0:
            req = urllib.request.Request(self.url, headers={**_HEADERS, "Range": "bytes=0-0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                self.url = resp.geturl()
                content_range = resp.headers.get("Content-Range", "")
                if "/" in content_range:
                    total_str = content_range.rsplit("/", 1)[-1].strip()
                    if total_str.isdigit():
                        self.size = int(total_str)
                if self.size <= 0:
                    self.size = int(resp.headers.get("Content-Length", 0))

        if self.size <= 0:
            raise ValueError("Cannot determine remote zip file size")

    def read(self, size: int = -1) -> bytes:
        if size == -1:
            size = self.size - self.pos
        if size <= 0 or self.pos >= self.size:
            return b""
        end = min(self.pos + size - 1, self.size - 1)
        last_err: Optional[Exception] = None
        for attempt in range(3):
            try:
                req = urllib.request.Request(
                    self.url,
                    headers={**_HEADERS, "Range": f"bytes={self.pos}-{end}"},
                )
                with urllib.request.urlopen(req, timeout=self._timeout) as resp:
                    data = resp.read()
                self.pos += len(data)
                return data
            except (urllib.error.URLError, TimeoutError, OSError) as e:
                last_err = e
                time.sleep(1.5 * (attempt + 1))
        raise RuntimeError(f"Failed to read remote range {self.pos}-{end}: {last_err}")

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


def _calc_slot_super_size(raw_size: int) -> int:
    if raw_size <= 0:
        return 0
    next_64m = ((raw_size + _ALIGN_64M - 1) // _ALIGN_64M) * _ALIGN_64M
    gap = next_64m - raw_size
    if gap == 0:
        return raw_size
    # Chuẩn AOSP/Xiaomi thường đặt group_size = super - 4MiB (hoặc 2..8MiB)
    if gap <= 8 * _ALIGN_1M:
        return next_64m
    # Máy có super không chia hết cho 64 MiB (một số máy MTK)
    return ((raw_size + _META_RESERVE + _ALIGN_1M - 1) // _ALIGN_1M) * _ALIGN_1M


def extract_manifest_info(manifest_bytes: bytes) -> Optional[Dict[str, Any]]:
    reader = ProtoReader(manifest_bytes)
    dpm_bytes = None
    block_size = 4096

    while not reader.eof():
        field_num, wire_type = reader.read_tag()
        if field_num == 3 and wire_type == 0:
            val = reader.read_varint()
            if val > 0:
                block_size = val
        elif field_num == 15 and wire_type == 2:
            dpm_bytes = reader.read_bytes()
        elif field_num is not None:
            reader.skip_wire_type(wire_type)

    if not dpm_bytes:
        return None

    dpm_reader = ProtoReader(dpm_bytes)
    snapshot_enabled = False
    vabc_enabled = False
    raw_groups: List[bytes] = []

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
        partitions: List[str] = []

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

        if name:
            parsed_groups.append(
                {"name": name, "size": size, "partitions": partitions}
            )

    is_vab = snapshot_enabled or vabc_enabled
    if vabc_enabled:
        ota_type = "Virtual A/B Compression"
    elif snapshot_enabled:
        ota_type = "Virtual A/B"
    else:
        ota_type = "A/B"

    total_group_size = sum(g["size"] for g in parsed_groups)
    slot_size = _calc_slot_super_size(total_group_size)
    device_size = slot_size if is_vab else slot_size * 2

    return {
        "architecture": ota_type,
        "is_vab": is_vab,
        "snapshot_enabled": snapshot_enabled,
        "vabc_enabled": vabc_enabled,
        "block_size": block_size,
        "device_size": device_size,
        "groups": parsed_groups,
    }


@contextmanager
def loading_animation(message: str = "Reading payload.bin", enabled: bool = True) -> Generator:
    if not enabled or not sys.stdout.isatty():
        yield
        return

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
    if not info:
        print("\nDynamic Partition Metadata Not Found")
        return

    print(f"\nArchitecture:\n> {info['architecture']}")
    print(
        f"\nSuper Device Size:\n> {info['device_size'] / _GIB:.2f} GiB ({info['device_size']})"
    )
    print(f"\nBlock Size:\n> {info['block_size']}")

    groups = info.get("groups", [])
    for i, g in enumerate(groups):
        print(f"\nGroup:\n> {g['name']}")
        print(f"\nMax Group Size:\n> {g['size'] / _GIB:.2f} GiB ({g['size']})")
        if g["partitions"]:
            print("\nPartitions:\n> " + "\n> ".join(g["partitions"]))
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
    parser = argparse.ArgumentParser(
        description="Read dynamic partition / super info from payload.bin, OTA zip, or URL"
    )
    parser.add_argument("target", help="Path to payload.bin, ota.zip, or HTTP(S) URL")
    parser.add_argument(
        "--json", action="store_true", help="Print JSON output only to stdout"
    )
    parser.add_argument(
        "--json-out", metavar="FILE", help="Write JSON output to FILE and print summary"
    )
    args = parser.parse_args()

    processor = (
        _process_url
        if args.target.startswith(("http://", "https://"))
        else _process_local
    )

    try:
        with loading_animation(enabled=not args.json):
            raw_manifest = processor(args.target)
            info = extract_manifest_info(raw_manifest)

        if not info:
            raise ValueError("DynamicPartitionMetadata not found in payload.bin")

        if args.json_out:
            with open(args.json_out, "w", encoding="utf-8") as out_f:
                json.dump(info, out_f, indent=2)

        if args.json:
            print(json.dumps(info, indent=2))
        else:
            print_manifest(info)
    except (OSError, ValueError, RuntimeError, urllib.error.URLError) as e:
        print(f"Error: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
