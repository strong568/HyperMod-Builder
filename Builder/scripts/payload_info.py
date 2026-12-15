#!/usr/bin/env python3
# - extended with metadata device detection, JSON output & super_size.json sync (with GiB)

import argparse
import json
import os
import re
import sys
import struct
import urllib.request
import urllib.error
import zipfile
import threading
import time
from contextlib import contextmanager
from typing import IO, Generator, Dict, Any, Optional, List, Tuple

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


def _format_gb(size_bytes: int) -> str:
    if size_bytes <= 0:
        return "0G"
    gb = size_bytes / _GIB
    text = f"{gb:.2f}".rstrip("0").rstrip(".")
    return f"{text}G"


class RemoteZipFile:
    __slots__ = ("url", "size", "pos", "_timeout")

    def __init__(self, url: str, timeout: int = _REQUEST_TIMEOUT) -> None:
        self.url = url
        self._timeout = timeout
        self.size = 0
        self.pos = 0

        try:
            req = urllib.request.Request(url, headers=_HEADERS, method="HEAD")
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                self.url = resp.geturl()
                self.size = int(resp.headers.get("Content-Length", 0))
        except (urllib.error.URLError, ValueError):
            self.size = 0

        if self.size <= 0:
            req = urllib.request.Request(
                self.url, headers={**_HEADERS, "Range": "bytes=0-0"}
            )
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
    if gap <= 8 * _ALIGN_1M:
        return next_64m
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
        "payload_device_size": device_size,
        "device_size": device_size,
        "device_size_gb": _format_gb(device_size),
        "groups": parsed_groups,
    }


def _normalize_codename(raw: str) -> str:
    s = raw.strip().split(",")[0].strip()
    if not s:
        return ""
    if any(c.isupper() for c in s):
        s = re.sub(
            r"(EEA|IN|RU|ID|TW|TR|JP|KR|LM|MX|ZA|CL|DC|VF|OR|TI|HG|TM)?Global$",
            "",
            s,
        )
    return re.sub(r"[^a-z0-9_.-]", "", s.lower())


def _extract_device_from_zip(zf: zipfile.ZipFile) -> str:
    meta_path = "META-INF/com/android/metadata"
    if meta_path not in zf.namelist():
        return ""
    try:
        text = zf.read(meta_path).decode("utf-8", errors="ignore")
    except Exception:
        return ""

    props: Dict[str, str] = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            props[k.strip()] = v.strip()

    if props.get("pre-device"):
        dev = _normalize_codename(props["pre-device"])
        if dev:
            return dev

    post_build = props.get("post-build", "")
    if "/" in post_build:
        left = post_build.split(":", 1)[0]
        parts = left.split("/")
        if len(parts) >= 3 and parts[2]:
            return _normalize_codename(parts[2])

    return ""


def _guess_device_from_target(target: str) -> str:
    fname = os.path.basename(target.split("?", 1)[0])
    m = re.match(r"^miui_([A-Za-z0-9]+)_", fname)
    if m:
        return _normalize_codename(m.group(1))
    m = re.match(r"^([a-z0-9_]+)-ota_", fname, re.IGNORECASE)
    if m:
        return _normalize_codename(m.group(1))
    return ""


def parse_payload_file(f: IO[bytes]) -> bytes:
    if f.read(4) != _PAYLOAD_MAGIC:
        raise ValueError("Invalid payload.bin: bad magic bytes")
    version = struct.unpack(">Q", f.read(8))[0]
    manifest_size = struct.unpack(">Q", f.read(8))[0]
    if version == 2:
        f.read(4)
    return f.read(manifest_size)


def _process_url(url: str) -> Tuple[bytes, str]:
    remote = RemoteZipFile(url)
    with zipfile.ZipFile(remote) as zf:
        if "payload.bin" not in zf.namelist():
            raise ValueError("payload.bin not found in remote zip")
        device = _extract_device_from_zip(zf)
        with zf.open("payload.bin") as f:
            return parse_payload_file(f), device


def _process_local(path: str) -> Tuple[bytes, str]:
    if not os.path.exists(path):
        raise FileNotFoundError(f"File not found: {path}")
    if path.endswith(".zip"):
        with zipfile.ZipFile(path) as zf:
            if "payload.bin" not in zf.namelist():
                raise ValueError("payload.bin not found in zip")
            device = _extract_device_from_zip(zf)
            with zf.open("payload.bin") as f:
                return parse_payload_file(f), device
    with open(path, "rb") as f:
        return parse_payload_file(f), ""


def _save_super_db(db_path: str, db: Dict[str, Any]) -> None:
    for entry in db.values():
        if isinstance(entry, dict) and isinstance(entry.get("super_size"), int):
            entry["super_size_gb"] = _format_gb(entry["super_size"])
    os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
    with open(db_path, "w", encoding="utf-8") as f:
        json.dump(db, f, indent=2, sort_keys=True)
        f.write("\n")


def sync_super_db(
    db_path: str,
    device: str,
    payload_size: int,
    update_db: bool = False,
    force_update: bool = False,
) -> Dict[str, Any]:
    db: Dict[str, Any] = {}
    if os.path.exists(db_path):
        with open(db_path, "r", encoding="utf-8") as f:
            db = json.load(f)

    result: Dict[str, Any] = {
        "db_status": "skipped",
        "db_updated": False,
        "super_size_source": "payload.bin",
        "final_device_size": payload_size,
    }

    if not device:
        result["db_status"] = "no_device_codename"
        return result

    existing = db.get(device)
    if isinstance(existing, dict) and isinstance(existing.get("super_size"), int):
        db_size = existing["super_size"]
        if db_size == payload_size:
            result["db_status"] = "matched"
            result["super_size_source"] = "super_size.json"
            result["final_device_size"] = db_size
            if update_db and existing.get("super_size_gb") != _format_gb(db_size):
                _save_super_db(db_path, db)
                result["db_updated"] = True
        elif force_update and update_db and payload_size > 0:
            db[device] = {
                "super_size": payload_size,
                "super_size_gb": _format_gb(payload_size),
            }
            _save_super_db(db_path, db)
            result["db_status"] = f"overwritten (old={db_size}, new={payload_size})"
            result["db_updated"] = True
            result["super_size_source"] = "payload.bin"
            result["final_device_size"] = payload_size
        else:
            result["db_status"] = f"mismatch (json={db_size}, payload={payload_size})"
            result["super_size_source"] = "super_size.json"
            result["final_device_size"] = db_size
            if update_db and existing.get("super_size_gb") != _format_gb(db_size):
                _save_super_db(db_path, db)
                result["db_updated"] = True
    else:
        if update_db and payload_size > 0:
            db[device] = {
                "super_size": payload_size,
                "super_size_gb": _format_gb(payload_size),
            }
            _save_super_db(db_path, db)
            result["db_status"] = "added"
            result["db_updated"] = True
        else:
            result["db_status"] = "not_found"

    return result


@contextmanager
def loading_animation(
    message: str = "Reading payload.bin", enabled: bool = True
) -> Generator:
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


def print_manifest(info: Dict[str, Any]) -> None:
    print(f"\nDevice:\n> {info.get('device') or 'unknown'}")
    print(f"\nArchitecture:\n> {info['architecture']}")
    print(
        f"\nSuper Device Size ({info.get('super_size_source', 'payload.bin')}):\n"
        f"> {info['device_size_gb']} ({info['device_size']})"
    )
    if info.get("db_status"):
        print(f"\nsuper_size.json status:\n> {info['db_status']}")
    print(f"\nBlock Size:\n> {info['block_size']}")

    groups = info.get("groups", [])
    for i, g in enumerate(groups):
        print(f"\nGroup:\n> {g['name']}")
        print(f"\nMax Group Size:\n> {_format_gb(g['size'])} ({g['size']})")
        if g["partitions"]:
            print("\nPartitions:\n> " + "\n> ".join(g["partitions"]))
        if i < len(groups) - 1:
            print()


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Read super info from payload.bin/OTA URL and sync Builder/super_size.json"
    )
    parser.add_argument(
        "targets",
        nargs="+",
        help="One or more paths/URLs to payload.bin or OTA zip",
    )
    parser.add_argument("--device", default="", help="Override device codename")
    parser.add_argument(
        "--super-db",
        default="",
        help="Path to super_size.json to compare/update",
    )
    parser.add_argument(
        "--update-db",
        action="store_true",
        help="Insert device into super_size.json if missing",
    )
    parser.add_argument(
        "--force-update",
        action="store_true",
        help="Overwrite existing super_size in super_size.json if different",
    )
    parser.add_argument(
        "--json", action="store_true", help="Print JSON output only to stdout"
    )
    parser.add_argument(
        "--json-out",
        metavar="FILE",
        help="Write JSON output (last target) to FILE",
    )
    args = parser.parse_args()

    results = []
    for target in args.targets:
        processor = (
            _process_url
            if target.startswith(("http://", "https://"))
            else _process_local
        )
        try:
            with loading_animation(enabled=not args.json):
                raw_manifest, meta_device = processor(target)
                info = extract_manifest_info(raw_manifest)

            if not info:
                raise ValueError("DynamicPartitionMetadata not found in payload.bin")

            device = (
                _normalize_codename(args.device)
                or meta_device
                or _guess_device_from_target(target)
            )
            info["device"] = device

            if args.super_db:
                sync_res = sync_super_db(
                    db_path=args.super_db,
                    device=device,
                    payload_size=info["payload_device_size"],
                    update_db=args.update_db,
                    force_update=args.force_update,
                )
                info["device_size"] = sync_res["final_device_size"]
                info["device_size_gb"] = _format_gb(sync_res["final_device_size"])
                info["super_size_source"] = sync_res["super_size_source"]
                info["db_status"] = sync_res["db_status"]
                info["db_updated"] = sync_res["db_updated"]

            results.append(info)

            if args.json_out:
                with open(args.json_out, "w", encoding="utf-8") as out_f:
                    json.dump(info, out_f, indent=2)

            if not args.json:
                print_manifest(info)
        except (OSError, ValueError, RuntimeError, urllib.error.URLError) as e:
            print(f"Error processing {target}: {e}", file=sys.stderr)
            sys.exit(1)

    if args.json:
        print(json.dumps(results[0] if len(results) == 1 else results, indent=2))


if __name__ == "__main__":
    main()
