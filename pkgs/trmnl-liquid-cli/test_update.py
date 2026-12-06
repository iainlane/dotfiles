import hashlib
import io
import os
import struct
import tarfile
import tempfile
import unittest
import zlib
from pathlib import Path
from unittest.mock import patch

import update


def section(number: int, payload: bytes) -> bytes:
    header = bytearray(64)
    header[:8] = b"DWARFS\x02\x05"
    struct.pack_into("<I", header, 48, number)
    struct.pack_into("<Q", header, 56, len(payload))
    return bytes(header) + payload


def pressed_package(
    slice_payload: bytes,
    mount: str = "/__tfs__",
    manifest_sha: str | None = None,
    with_manifest: bool = True,
) -> bytes:
    """Build a minimal pressed (tpkg) package around the given slice."""
    if manifest_sha is None:
        manifest_sha = hashlib.sha256(slice_payload).hexdigest()
    manifest = (
        "schema_version: 1\n"
        "pressed_by: '2.8.90'\n"
        "lock:\n"
        "  slices:\n"
        "  - name: trmnl-liquid-cli\n"
        "    slot: 0\n"
        f"    sha256: '{manifest_sha}'\n"
    ).encode()
    bootstrap = b"BOOTSTRAP"
    offset = len(bootstrap)
    slot_table_offset = offset + len(slice_payload)
    record = bytearray(280)
    struct.pack_into("<QQ", record, 0, offset, len(slice_payload))
    struct.pack_into("<I", record, 16, 5)
    record[24 : 24 + len(mount)] = mount.encode()
    extension = struct.pack(">II", 2, len(manifest)) + manifest if with_manifest else b""
    header = bytearray(166)
    header[:10] = update.TPKG_MAGIC
    struct.pack_into("<III", header, 10, 1, 0xC, 1)
    struct.pack_into("<Q", header, 22, slot_table_offset)
    struct.pack_into("<I", header, 158, 1)
    struct.pack_into(
        "<I", header, 162, zlib.crc32(bytes(header[:162])) & 0xFFFFFFFF
    )
    return bootstrap + slice_payload + bytes(record) + extension + bytes(header)


class UpdateTests(unittest.TestCase):
    def test_stable_container_tags(self):
        tags = ["latest", "0.1.0", "0.2.0", "0.3.0-rc1", "0.10.0"]
        self.assertEqual(update.latest_version(tags), "0.10.0")

    def test_embedded_filesystem_has_elf_bytes_after_it(self):
        image = section(0, b"data") + section(1, b"metadata")
        self.assertEqual(
            update.embedded_filesystem(b"ELF prefix" + image + b"ELF suffix"), image
        )

    def test_truncated_filesystem_is_rejected(self):
        with self.assertRaisesRegex(update.UpdateError, "truncated"):
            update.embedded_filesystem(b"ELF prefix" + section(0, b"data")[:-1])

    def test_pressed_package_slice_is_extracted_and_verified(self):
        payload = b"LMFS" + b"image bytes"
        image, filesystem, pressed = update.app_filesystem(pressed_package(payload))
        self.assertEqual(image, payload)
        self.assertEqual(filesystem, "limnifs")
        self.assertEqual(pressed["pressed_by"], "2.8.90")
        self.assertEqual(
            pressed["slice_sha256"], hashlib.sha256(payload).hexdigest()
        )

    def test_pressed_package_slice_checksum_mismatch_is_rejected(self):
        payload = b"LMFS" + b"image bytes"
        binary = pressed_package(payload, manifest_sha="0" * 64)
        with self.assertRaisesRegex(update.UpdateError, "does not match"):
            update.app_filesystem(binary)

    def test_pressed_package_without_application_slice_is_rejected(self):
        binary = pressed_package(b"LMFS" + b"image bytes", mount="/other")
        with self.assertRaisesRegex(update.UpdateError, "no application slice"):
            update.app_filesystem(binary)

    def test_pressed_package_without_manifest_is_rejected(self):
        binary = pressed_package(b"LMFS" + b"image bytes", with_manifest=False)
        with self.assertRaisesRegex(update.UpdateError, "no manifest"):
            update.app_filesystem(binary)

    def test_corrupt_pressed_trailer_is_rejected_not_treated_as_classic(self):
        binary = bytearray(pressed_package(b"LMFS" + b"image bytes"))
        binary[-1] ^= 0xFF
        with self.assertRaisesRegex(update.UpdateError, "checksum"):
            update.app_filesystem(bytes(binary))

    def test_classic_package_without_trailer_falls_back_to_dwarfs(self):
        image = section(0, b"data")
        self.assertEqual(
            update.app_filesystem(b"ELF prefix" + image + b"ELF suffix"),
            (image, "dwarfs", {}),
        )

    def test_publish_tree_replaces_directory_and_makes_it_writable(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "locales"
            (target / "de").mkdir(parents=True)
            (target / "de" / "old.yml").write_text("old")
            source = root / "new"
            (source / "de").mkdir(parents=True)
            (source / "de" / "new.yml").write_text("new")
            os.chmod(source / "de" / "new.yml", 0o444)
            os.chmod(source / "de", 0o555)
            os.chmod(source, 0o555)
            update.publish_tree(root, "locales", source)
            published = target / "de" / "new.yml"
            self.assertEqual(published.read_text(), "new")
            self.assertTrue(os.access(published, os.W_OK))
            self.assertFalse((target / "de" / "old.yml").exists())

    def test_publish_tree_failure_restores_original(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "locales"
            (target / "de").mkdir(parents=True)
            (target / "de" / "old.yml").write_text("old")
            source = root / "new"
            (source / "de").mkdir(parents=True)
            (source / "de" / "new.yml").write_text("new")
            copytree = update.shutil.copytree

            def fail_new_tree(src, dst, *args, **kwargs):
                if src == source:
                    raise OSError("injected tree failure")
                return copytree(src, dst, *args, **kwargs)

            with (
                patch.object(
                    update.shutil, "copytree", side_effect=fail_new_tree
                ),
                self.assertRaisesRegex(OSError, "injected"),
            ):
                update.publish_tree(root, "locales", source)
            self.assertEqual((target / "de" / "old.yml").read_text(), "old")
            self.assertFalse((target / "de" / "new.yml").exists())

    def test_publication_failure_restores_all_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            originals = {"first": b"original first", "second": b"original second"}
            for name, content in originals.items():
                (root / name).write_bytes(content)
            replace = update.os.replace

            def fail_second(source, destination):
                if destination.name == "second":
                    raise OSError("injected publication failure")
                replace(source, destination)

            with (
                patch.object(update.os, "replace", side_effect=fail_second),
                self.assertRaisesRegex(OSError, "injected"),
            ):
                update.publish(
                    root, {"first": b"changed first", "second": b"changed second"}
                )
            self.assertEqual(
                {name: (root / name).read_bytes() for name in originals}, originals
            )

    def test_registry_blob_rejects_changed_bytes(self):
        registry = update.Registry.__new__(update.Registry)
        registry.headers = {}
        with (
            patch.object(update, "fetch", return_value=b"changed"),
            self.assertRaisesRegex(update.UpdateError, "do not match"),
        ):
            registry.blob("blobs/expected", "sha256:" + "0" * 64)

    def test_removed_container_binary_is_not_read_from_a_lower_layer(self):
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w") as archive:
            member = tarfile.TarInfo("usr/local/bin/.wh.trmnl-liquid-cli")
            archive.addfile(member)
        lower = io.BytesIO()
        with tarfile.open(fileobj=lower, mode="w") as archive:
            member = tarfile.TarInfo("usr/local/bin/trmnl-liquid-cli")
            member.size = len(b"old binary")
            archive.addfile(member, io.BytesIO(b"old binary"))
        registry = update.Registry.__new__(update.Registry)
        registry.headers = {}
        with (
            patch.object(
                registry, "blob", side_effect=[buffer.getvalue(), lower.getvalue()]
            ) as blob,
            self.assertRaisesRegex(update.UpdateError, "removed"),
        ):
            registry.binary(update.Release("0.2.0", "manifest", ["lower", "upper"]))
        self.assertEqual(blob.call_count, 1)

    def test_replaced_container_binary_is_not_read_from_a_lower_layer(self):
        upper = io.BytesIO()
        with tarfile.open(fileobj=upper, mode="w") as archive:
            member = tarfile.TarInfo("usr/local/bin/trmnl-liquid-cli")
            member.type = tarfile.SYMTYPE
            member.linkname = "/different/program"
            archive.addfile(member)
        lower = io.BytesIO()
        with tarfile.open(fileobj=lower, mode="w") as archive:
            member = tarfile.TarInfo("usr/local/bin/trmnl-liquid-cli")
            member.size = len(b"old binary")
            archive.addfile(member, io.BytesIO(b"old binary"))
        registry = update.Registry.__new__(update.Registry)
        registry.headers = {}
        with (
            patch.object(
                registry, "blob", side_effect=[upper.getvalue(), lower.getvalue()]
            ) as blob,
            self.assertRaisesRegex(update.UpdateError, "regular file"),
        ):
            registry.binary(update.Release("0.2.0", "manifest", ["lower", "upper"]))
        self.assertEqual(blob.call_count, 1)


if __name__ == "__main__":
    unittest.main()
