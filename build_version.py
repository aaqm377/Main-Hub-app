"""Stamp an app bundle with the release version and a new local build number."""

import fcntl
import os
from pathlib import Path
import plistlib
import re
import sys
from tempfile import NamedTemporaryFile


VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")


def _number(value):
    if not isinstance(value, str) or re.fullmatch(r"[1-9][0-9]*", value) is None:
        raise ValueError(f"Expected a positive integer build number, got {value!r}.")
    return int(value)


def _plist(path):
    with path.open("rb") as handle:
        return plistlib.load(handle)


def stamp(source, destination, counter, installed_plists):
    metadata = _plist(source)
    version = metadata["CFBundleShortVersionString"]
    if not isinstance(version, str) or VERSION.fullmatch(version) is None:
        raise ValueError("Set CFBundleShortVersionString to major.minor.patch in Info.plist.")
    floor = _number(metadata["CFBundleVersion"])

    counter.parent.mkdir(parents=True, exist_ok=True)
    # A separate lock file keeps concurrent builds synchronized across atomic counter replacement.
    with counter.with_name(counter.name + ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if counter.exists():
            previous = _number(counter.read_text().strip())
        else:
            previous = max(
                (_number(_plist(path)["CFBundleVersion"]) for path in installed_plists if path.is_file()),
                default=0,
            )
        build = max(floor, previous + 1)
        with NamedTemporaryFile(mode="w", dir=counter.parent, delete=False) as temporary:
            temporary.write(f"{build}\n")
        temporary_path = Path(temporary.name)
        try:
            temporary_path.replace(counter)
        finally:
            temporary_path.unlink(missing_ok=True)

    metadata["CFBundleVersion"] = str(build)
    with destination.open("wb") as handle:
        plistlib.dump(metadata, handle, sort_keys=False)


if __name__ == "__main__":
    home = Path.home()
    default_counter = home / "Library/Application Support/Main Hub Build/last-build"
    counter = Path(os.environ.get("MAIN_HUB_BUILD_STATE", default_counter)).expanduser()
    installed = [
        home / "Applications" / name / "Contents/Info.plist"
        for name in ("Main Hub.app", "Main Hub Check.app")
    ]
    try:
        stamp(Path(sys.argv[1]), Path(sys.argv[2]), counter, installed)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit(f"Could not stamp Main Hub version: {error}")
