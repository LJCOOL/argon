"""Regenerate tiny ZIP fixtures with Python's standard archive writer."""
import io
from pathlib import Path
import struct
import zipfile

ROOT = Path(__file__).parent


class StreamingBuffer(io.BytesIO):
    def seekable(self):
        return False

    def seek(self, *args):
        raise io.UnsupportedOperation()


def archive(name, entries, compression=zipfile.ZIP_STORED, streaming=False):
    buffer = StreamingBuffer() if streaming else io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=compression) as writer:
        for filename, data in entries:
            info = zipfile.ZipInfo(filename, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = compression
            writer.writestr(info, data)
    data = buffer.getvalue()
    (ROOT / name).write_bytes(data)
    return data


entries = [("folder/", b""), ("readme.txt", b"notes"),
           ("folder/INNER.GB", b"cartridge payload")]
stored = archive("stored.zip", entries)
archive("deflated.zip", entries, zipfile.ZIP_DEFLATED)
deflated = archive("extra-output.zip", [("game.gb", b"cartridge payload")], zipfile.ZIP_DEFLATED)
archive("descriptor.zip", entries, zipfile.ZIP_DEFLATED, streaming=True)
archive("multiple.zip", [("one.gb", b"one"), ("two.gbc", b"two")])
archive("wrong-system.zip", [("game.gba", b"game")])
archive("ds.zip", [("game.nds", b"ds cartridge")])
archive("unsafe.zip", [("../game.gb", b"game")])
archive("empty.zip", [("game.gb", b"")])
archive("unsupported.zip", [("game.gb", b"game")], zipfile.ZIP_BZIP2)
archive("metadata.zip", entries + [("__MACOSX/._INNER.GB", b"metadata")])

bad = bytearray(stored)
bad[bad.find(b"cartridge payload")] ^= 1
(ROOT / "bad-crc.zip").write_bytes(bad)
(ROOT / "truncated.zip").write_bytes(stored[:-8])

large = bytearray(archive("oversized.zip", [("game.gb", b"game")]))
struct.pack_into("<I", large, large.find(b"PK\x01\x02") + 24, 0x10000001)
(ROOT / "oversized.zip").write_bytes(large)

extra_output = bytearray(deflated)
struct.pack_into("<I", extra_output, 22, 16)
struct.pack_into("<I", extra_output, extra_output.find(b"PK\x01\x02") + 24, 16)
(ROOT / "extra-output.zip").write_bytes(extra_output)

encrypted = bytearray(deflated)
struct.pack_into("<H", encrypted, 6, 1)
struct.pack_into("<H", encrypted, encrypted.find(b"PK\x01\x02") + 8, 1)
(ROOT / "encrypted.zip").write_bytes(encrypted)

mismatched = bytearray(deflated)
struct.pack_into("<H", mismatched, 8, 0)
(ROOT / "mismatched-header.zip").write_bytes(mismatched)
