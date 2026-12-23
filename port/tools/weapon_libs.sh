#!/bin/bash
# The libraries that port/blender needs, for the Python inside the app: fetched from PyPI once, checked, and unpacked into <dest>
# without tests and headers. weapon_libs.sh <dest>
set -euo pipefail
DEST="$1"
rm -rf "$DEST.part"; mkdir -p "$DEST.part/wheels"
get() {                                                    # name of the package, file, checksum
  local url
  url="$(curl -sf "https://pypi.org/pypi/$1/$2/json" | python3 -c 'import json, sys; print(next(u["url"] for u in json.load(sys.stdin)["urls"] if u["filename"] == sys.argv[1]))' "$3")"
  curl -sfL -o "$DEST.part/wheels/$3" "$url"
  echo "$4  $DEST.part/wheels/$3" | shasum -a 256 -c - >/dev/null || { echo "$3 is not the file that was expected" >&2; exit 1; }
  /usr/bin/unzip -q "$DEST.part/wheels/$3" -d "$DEST.part"
}
get numpy 2.5.5 numpy-2.5.5-cp312-cp312-macosx_14_0_arm64.whl a3856a97e48ed8371c680fb04120b99fbcc29f2076ebe6dc3deb34f77947c5ca
get scipy 1.18.1 scipy-1.18.1-cp312-cp312-macosx_14_0_arm64.whl 7bbf207c4453ce1ad2e00b17313852b33310b83090c2311bdaf97f93c0380d12
get opencv-python-headless 5.1.0.95 opencv_python_headless-5.1.0.95-cp37-abi3-macosx_15_0_arm64.whl 512f5c704eeedd0c550cf2daca42e4312f6d30bb047680f1563c661eb9ee7e82
get pillow 13.0.0 pillow-13.0.0-cp312-cp312-macosx_11_0_arm64.whl fc481f742ccda20e9ed760b8f978dff50f2a4e9bc253ac167fb0a05b0783ef52
rm -r "$DEST.part/wheels"
find "$DEST.part" -type d \( -name tests -o -name include \) -prune -exec rm -r {} +
rm -rf "$DEST"; mv "$DEST.part" "$DEST"
