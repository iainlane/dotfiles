import argparse
import hashlib
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zlib
from dataclasses import dataclass
from pathlib import Path, PurePosixPath


class UpdateError(Exception):
    pass


def fetch(url: str, headers: dict[str, str] | None = None) -> bytes:
    request = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def json_object(data: bytes) -> dict[str, object]:
    value = json.loads(data)
    if not isinstance(value, dict):
        raise UpdateError("Expected a JSON object from the release API.")
    return value


def latest_version(tags: list[str]) -> str:
    versions = [tag for tag in tags if re.fullmatch(r"\d+\.\d+\.\d+", tag)]
    if not versions:
        raise UpdateError("No stable Liquid CLI container tags found.")
    return max(versions, key=lambda tag: tuple(int(part) for part in tag.split(".")))


def embedded_filesystem(binary: bytes) -> bytes:
    magic = b"DWARFS\x02\x05"
    start = binary.find(magic)
    if start < 0:
        raise UpdateError("No supported DwarFS 2.5 image found in the Liquid CLI.")
    position = start
    number = 0
    while binary[position : position + len(magic)] == magic:
        if position + 64 > len(binary):
            raise UpdateError("The embedded filesystem header is truncated.")
        section_number = struct.unpack_from("<I", binary, position + 48)[0]
        if section_number != number:
            raise UpdateError("Unexpected embedded filesystem section sequence.")
        length = struct.unpack_from("<Q", binary, position + 56)[0]
        end = position + 64 + length
        if end > len(binary):
            raise UpdateError("The embedded filesystem payload is truncated.")
        position = end
        number += 1
    # The filesystem ends inside an ELF segment. Passing the rest of that
    # segment to DwarFS makes the reader interpret ELF bytes as sections.
    return binary[start:position]


# A tebako "pressed" package (tebako 2.x, reader era 2) carries a 166-byte
# trailer at the end of the binary: the TEBAKOTFS magic, a version, flags,
# a slot count, a slot table offset, a 128-byte runtime reference, a
# launcher ABI and a CRC32 over the first 162 header bytes. Each 280-byte
# slot record holds an offset, a size, a format id, flags and a NUL-padded
# mount point. Extension blocks sit between the slot table and the header
# as [u32be type][u32be length][payload]; type 2 is the package manifest
# in YAML. The application slice is the slot mounted at /__tfs__; its
# bytes are a LimniFS image, identified by the LMFS magic. See
# https://tebako.org/docs/architecture/concepts/ and the tpkg crate in
# tamatebako/tebako for the authoritative layout.
TPKG_MAGIC = b"TEBAKOTFS\x00"
TPKG_HEADER_SIZE = 166
TPKG_SLOT_SIZE = 280
TPKG_APP_MOUNT = "/__tfs__"


@dataclass(frozen=True)
class TpkgSlot:
    offset: int
    size: int
    format_id: int
    mount_point: str


@dataclass(frozen=True)
class TpkgPackage:
    slots: list[TpkgSlot]
    manifest: str


def tpkg_trailer(binary: bytes) -> TpkgPackage | None:
    """Parse the trailer of a pressed (tpkg) package, or return None when
    the binary is a classic package with no trailer. A trailer whose magic
    is present but whose contents do not check out is corrupt, not classic:
    that raises rather than falling back."""
    if len(binary) < TPKG_HEADER_SIZE:
        return None
    header = binary[-TPKG_HEADER_SIZE:]
    if header[: len(TPKG_MAGIC)] != TPKG_MAGIC:
        return None
    (version,) = struct.unpack_from("<I", header, 10)
    (slot_count,) = struct.unpack_from("<I", header, 18)
    (slot_table_offset,) = struct.unpack_from("<Q", header, 22)
    (header_crc,) = struct.unpack_from("<I", header, 162)
    if version != 1:
        raise UpdateError(f"Unsupported pressed package trailer version {version}.")
    if not 1 <= slot_count <= 8:
        raise UpdateError(f"Unsupported pressed package slot count {slot_count}.")
    if zlib.crc32(header[:162]) & 0xFFFFFFFF != header_crc:
        raise UpdateError("The pressed package trailer checksum does not match.")
    if slot_table_offset + slot_count * TPKG_SLOT_SIZE > len(binary) - TPKG_HEADER_SIZE:
        raise UpdateError("The pressed package slot table runs past the trailer.")
    slots: list[TpkgSlot] = []
    for number in range(slot_count):
        record = binary[
            slot_table_offset + number * TPKG_SLOT_SIZE : slot_table_offset
            + (number + 1) * TPKG_SLOT_SIZE
        ]
        offset, size = struct.unpack_from("<QQ", record, 0)
        (format_id,) = struct.unpack_from("<I", record, 16)
        mount_point = record[24:].split(b"\x00", 1)[0].decode()
        if offset + size > slot_table_offset:
            raise UpdateError("A pressed package slot runs past the slot table.")
        slots.append(TpkgSlot(offset, size, format_id, mount_point))
    manifest: str | None = None
    position = slot_table_offset + slot_count * TPKG_SLOT_SIZE
    end = len(binary) - TPKG_HEADER_SIZE
    while position < end:
        if position + 8 > end:
            raise UpdateError("A pressed package extension block is truncated.")
        block_type, block_length = struct.unpack_from(">II", binary, position)
        if position + 8 + block_length > end:
            raise UpdateError("A pressed package extension block is truncated.")
        if block_type == 2 and manifest is None:
            manifest = binary[position + 8 : position + 8 + block_length].decode(
                "utf-8"
            )
        position += 8 + block_length
    if manifest is None:
        raise UpdateError("The pressed package has no manifest extension block.")
    return TpkgPackage(slots, manifest)


def _manifest_value(manifest: str, key: str) -> str:
    match = re.search(rf"^{key}: '([^']+)'$", manifest, re.MULTILINE)
    if match is None:
        raise UpdateError(f"The pressed package manifest has no {key}.")
    return match.group(1)


def _manifest_slice_sha256(manifest: str, slot: int) -> str:
    """Return the manifest checksum for the slice stored in the given slot."""
    lines = manifest.splitlines()
    in_slices = False
    for index, line in enumerate(lines):
        if line == "  slices:":
            in_slices = True
            continue
        if not in_slices:
            continue
        if line == f"    slot: {slot}":
            for following in lines[index + 1 :]:
                if following.startswith("  - "):
                    break
                match = re.fullmatch(r"    sha256: '([0-9a-f]{64})'", following)
                if match:
                    return match.group(1)
            break
    raise UpdateError(f"The pressed package manifest has no checksum for slice {slot}.")


def app_filesystem(binary: bytes) -> tuple[bytes, str, dict[str, str]]:
    """Return the application filesystem image from a released Liquid CLI
    binary, its format, and the pressed-package provenance (empty for a
    classic package). Pressed packages carry the slice as a LimniFS image;
    classic packages embed a DwarFS image, which is still accepted."""
    package = tpkg_trailer(binary)
    if package is None:
        return embedded_filesystem(binary), "dwarfs", {}
    app_index = next(
        (
            index
            for index, slot in enumerate(package.slots)
            if slot.mount_point == TPKG_APP_MOUNT
        ),
        None,
    )
    if app_index is None:
        raise UpdateError("The pressed package has no application slice.")
    slot = package.slots[app_index]
    image = binary[slot.offset : slot.offset + slot.size]
    if len(image) != slot.size:
        raise UpdateError("The pressed package application slice is truncated.")
    digest = hashlib.sha256(image).hexdigest()
    if digest != _manifest_slice_sha256(package.manifest, app_index):
        raise UpdateError("The application slice does not match the package manifest.")
    if image[:4] == b"LMFS":
        filesystem = "limnifs"
    elif image[:6] == b"DWARFS":
        filesystem = "dwarfs"
    else:
        raise UpdateError("The application slice is not a supported filesystem image.")
    return (
        image,
        filesystem,
        {
            "pressed_by": _manifest_value(package.manifest, "pressed_by"),
            "slice_sha256": digest,
        },
    )


def publish(package: Path, files: dict[str, bytes]) -> None:
    originals = {name: (package / name).read_bytes() for name in files}
    with tempfile.TemporaryDirectory(dir=package) as directory:
        staged = Path(directory)
        for name, content in files.items():
            (staged / name).write_bytes(content)
        try:
            for name in files:
                os.replace(staged / name, package / name)
        except OSError:
            for name, content in originals.items():
                (package / name).write_bytes(content)
            raise


def publish_tree(package: Path, name: str, source: Path) -> None:
    """Replace package/<name> with the contents of source, restoring the
    original tree if the replacement fails part-way. The copied tree is
    made writable: source trees come from a read-only Nix store, and a
    read-only copy would block the next update from replacing it."""
    target = package / name
    with tempfile.TemporaryDirectory(dir=package) as directory:
        backup = Path(directory) / name
        if target.is_dir():
            shutil.copytree(target, backup)
        try:
            if target.is_dir():
                shutil.rmtree(target)
            shutil.copytree(source, target)
            for root, dirs, files in os.walk(target):
                os.chmod(root, 0o755)
                for filename in files:
                    os.chmod(Path(root) / filename, 0o644)
        except OSError:
            if target.is_dir():
                shutil.rmtree(target)
            if backup.is_dir():
                shutil.copytree(backup, target)
            raise


@dataclass(frozen=True)
class Release:
    version: str
    manifest_digest: str
    layers: list[str]


class Registry:
    repository = "bnussbau/trmnl-liquid-cli"

    def __init__(self) -> None:
        token = json_object(
            fetch(
                "https://auth.docker.io/token?service=registry.docker.io"
                f"&scope=repository:{self.repository}:pull"
            )
        )["token"]
        if not isinstance(token, str):
            raise UpdateError("The registry did not return a pull token.")
        self.headers = {
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json",
        }

    def latest(self, platform: str) -> Release:
        url: str | None = (
            f"https://hub.docker.com/v2/repositories/{self.repository}/tags?page_size=100"
        )
        tags: list[str] = []
        while url:
            page = json_object(fetch(url))
            results = page["results"]
            if not isinstance(results, list):
                raise UpdateError("The registry tag response has no results list.")
            for result in results:
                if isinstance(result, dict) and isinstance(result.get("name"), str):
                    tags.append(result["name"])
            next_page = page.get("next")
            url = next_page if isinstance(next_page, str) else None
        version = latest_version(tags)
        tag = json_object(
            fetch(
                f"https://hub.docker.com/v2/repositories/{self.repository}/tags/{version}"
            )
        )
        images = tag["images"]
        if not isinstance(images, list):
            raise UpdateError("The registry tag has no images list.")
        os_name, architecture = platform.split("/")
        digests = [
            image["digest"]
            for image in images
            if isinstance(image, dict)
            and image.get("os") == os_name
            and image.get("architecture") == architecture
            and isinstance(image.get("digest"), str)
        ]
        if len(digests) != 1:
            raise UpdateError(f"Expected one Liquid CLI image for {platform}.")
        digest = digests[0]
        manifest = json_object(self.blob(f"manifests/{digest}", digest))
        layers = manifest["layers"]
        if not isinstance(layers, list):
            raise UpdateError("The image manifest has no layers list.")
        layer_digests: list[str] = []
        for layer in layers:
            if not isinstance(layer, dict) or not isinstance(layer.get("digest"), str):
                raise UpdateError("An image layer has no digest.")
            layer_digests.append(layer["digest"])
        return Release(version, digest, layer_digests)

    def blob(self, path: str, digest: str) -> bytes:
        data = fetch(
            f"https://registry-1.docker.io/v2/{self.repository}/{path}", self.headers
        )
        if f"sha256:{hashlib.sha256(data).hexdigest()}" != digest:
            raise UpdateError(
                f"The registry returned bytes that do not match {digest}."
            )
        return data

    def binary(self, release: Release) -> tuple[bytes, str]:
        target = PurePosixPath("usr/local/bin/trmnl-liquid-cli")
        whiteouts = {
            str(path.parent / f".wh.{path.name}")
            for path in [target, *target.parents]
            if path.name
        } | {str(parent / ".wh..wh..opq") for parent in target.parents}
        for digest in reversed(release.layers):
            with tarfile.open(
                fileobj=io.BytesIO(self.blob(f"blobs/{digest}", digest))
            ) as archive:
                for member in archive.getmembers():
                    if member.name.lstrip("./") != "usr/local/bin/trmnl-liquid-cli":
                        continue
                    if not member.isfile():
                        raise UpdateError(
                            "The released Liquid CLI is not a regular file."
                        )
                    source = archive.extractfile(member)
                    if source is None:
                        raise UpdateError("The CLI file has no archive payload.")
                    return source.read(), digest
                paths = {
                    member.name.removeprefix("./").rstrip("/")
                    for member in archive.getmembers()
                }
                if paths & whiteouts:
                    raise UpdateError("An image layer removed the Liquid CLI binary.")
        raise UpdateError("The released image contains no Liquid CLI binary.")


def run(arguments: list[str], cwd: Path | None = None) -> str:
    return subprocess.check_output(arguments, cwd=cwd, text=True).strip()


def library_provenance(extracted: Path, version: str) -> dict[str, str]:
    gem_info = json_object(
        fetch(
            f"https://rubygems.org/api/v2/rubygems/trmnl-liquid/versions/{version}.json"
        )
    )
    gem = fetch(f"https://rubygems.org/downloads/trmnl-liquid-{version}.gem")
    digest = hashlib.sha256(gem).hexdigest()
    if gem_info.get("sha") != digest:
        raise UpdateError("The published Liquid gem does not match its checksum.")
    with tarfile.open(fileobj=io.BytesIO(gem)) as archive:
        data = archive.extractfile("data.tar.gz")
        if data is None:
            raise UpdateError("The Liquid gem has no source archive.")
        with tarfile.open(fileobj=io.BytesIO(data.read())) as sources:
            count = 0
            for member in sources.getmembers():
                if not member.isfile():
                    continue
                source = sources.extractfile(member)
                local = extracted / "library" / member.name
                if (
                    source is None
                    or not local.is_file()
                    or local.read_bytes() != source.read()
                ):
                    raise UpdateError(
                        f"The embedded Liquid gem differs at {member.name}."
                    )
                count += 1
    return {
        "library": f"trmnl-liquid {version}",
        "library_gem_sha256": digest,
        "library_comparison": f"All {count} source gem files match the embedded files byte for byte",
    }


def update(package: Path, force: bool) -> None:
    record = json_object((package / "source.json").read_bytes())
    platform = record["platform"]
    if not isinstance(platform, str):
        raise UpdateError("The provenance record has no platform.")
    registry = Registry()
    release = registry.latest(platform)
    if (
        record["image"] == f"{registry.repository}:{release.version}"
        and record["manifest_digest"] == release.manifest_digest
        and not force
    ):
        print(f"Liquid CLI is already on {release.version}.", file=sys.stderr)
        return
    binary, layer = registry.binary(release)
    root = Path(run(["git", "rev-parse", "--show-toplevel"], cwd=package))
    with tempfile.TemporaryDirectory(prefix="liquid-cli-update-") as directory:
        temporary = Path(directory)
        image_bytes, filesystem, pressed = app_filesystem(binary)
        image = temporary / (
            "filesystem.tfs" if filesystem == "limnifs" else "filesystem.dwarfs"
        )
        image.write_bytes(image_bytes)
        expression = (
            f"(builtins.getFlake {json.dumps(str(root))}).packages.aarch64-linux.trmnl-liquid-cli.extractSource "
            f'(builtins.path {{ path = {json.dumps(str(image))}; name = "trmnl-liquid-cli-filesystem"; }})'
        )
        extracted = Path(
            run(
                [
                    "nix",
                    "build",
                    "--impure",
                    "--expr",
                    expression,
                    "--no-link",
                    "--print-out-paths",
                ]
            )
        )
        raw = (extracted / "trmnl-liquid-cli.rb").read_bytes()
        normalized = raw.rstrip(b"\n") + b"\n"
        lockfile = (extracted / "Gemfile.lock").read_bytes()
        match = re.search(rb"^    trmnl-liquid \(([^)]+)\)$", lockfile, re.MULTILINE)
        if match is None:
            raise UpdateError("The released lockfile has no trmnl-liquid version.")
        version = match[1].decode()
        provenance = library_provenance(extracted, version)
        if record.get("library") != provenance["library"]:
            record.pop("library_git_tag", None)
            record.pop("library_git_commit", None)
        # The Ruby version comes from the lockfile the release was pressed
        # with, not from the binary: the pressed binary no longer carries a
        # plain-text version string to match against.
        ruby = re.search(
            rb"^RUBY VERSION\n\s+ruby (\d+\.\d+\.\d+)", lockfile, re.MULTILINE
        )
        if ruby is None:
            raise UpdateError("The released lockfile has no Ruby version.")
        record["ruby_version"] = ruby[1].decode()
        record.update(provenance)
        if filesystem == "limnifs":
            record.update(pressed)
        else:
            record.pop("pressed_by", None)
            record.pop("slice_sha256", None)
        record["filesystem"] = filesystem
        if raw == normalized:
            source_change = "No trailing-newline changes; all other source bytes match the recovered file"
        elif raw == normalized + b"\n":
            source_change = "Removed one trailing blank line; all other source bytes match the recovered file"
        else:
            source_change = "Normalised trailing newlines; all other source bytes match the recovered file"
        record.update(
            {
                "image": f"{registry.repository}:{release.version}",
                "manifest_digest": release.manifest_digest,
                "layer_digest": layer,
                "binary_sha256": hashlib.sha256(binary).hexdigest(),
                "cli_source_sha256": hashlib.sha256(raw).hexdigest(),
                "lockfile_sha256": hashlib.sha256(lockfile).hexdigest(),
                "packaged_cli_source_sha256": hashlib.sha256(normalized).hexdigest(),
                "packaged_cli_source_change": source_change,
            }
        )
        (temporary / "Gemfile").write_bytes((extracted / "Gemfile").read_bytes())
        (temporary / "Gemfile.lock").write_bytes(lockfile)
        run(["bundix"], cwd=temporary)
        locales = extracted / "locales"
        has_locales = locales.is_dir() and any(locales.iterdir())
        # The pressed CLI loads its locales from next to the script, so
        # they are vendored with the package. A pressed release without
        # them would silently render every locale as English.
        if filesystem == "limnifs" and not has_locales:
            raise UpdateError("The released source has no locales directory.")
        # Build the replacement files before touching the package: if a
        # read fails here, nothing has been mutated yet. publish() restores
        # the five files on failure but cannot restore locales, so the
        # locales must only be replaced once every input is in hand.
        files = {
            "trmnl-liquid-cli.rb": normalized,
            "Gemfile": (temporary / "Gemfile").read_bytes(),
            "Gemfile.lock": lockfile,
            "gemset.nix": (temporary / "gemset.nix").read_bytes(),
            "source.json": (json.dumps(record, indent=2) + "\n").encode(),
        }
        if has_locales:
            publish_tree(package, "locales", locales)
        publish(package, files)
    print(f"Updated Liquid CLI to {release.version}.", file=sys.stderr)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--force", action="store_true")
    arguments = parser.parse_args()
    try:
        update(Path.cwd(), arguments.force)
    except (
        UpdateError,
        OSError,
        ValueError,
        KeyError,
        TypeError,
        subprocess.CalledProcessError,
    ) as error:
        parser.exit(1, f"Liquid CLI update failed: {error}\n")


if __name__ == "__main__":
    main()
