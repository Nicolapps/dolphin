#!/usr/bin/env bash
# Runs the tests of the app's Python code (tests/), against the packages the app embeds: the
# yt-dlp, yt-dlp-ejs and certifi wheels pinned in scripts/bootstrap-python.sh, with the same
# checksums, unzipped into build/python-packages/ (no Python framework, no pip, no venv).
#
# Run by `just test` and by CI (.github/workflows/python.yml), with any python3: CI uses 3.14, the
# version the app embeds. Arguments go to unittest, e.g. `just test -k subrip`.
set -euo pipefail

cd "$(dirname "$0")/.."
PYTHON=${PYTHON:-python3}
PACKAGES_DIR=build/python-packages

# The pins, read from the bootstrap script so that there's one list of them.
eval "$(sed -n '/^PACKAGES=(/,/^)/p' scripts/bootstrap-python.sh)"

if command -v shasum >/dev/null; then sha256() { shasum -a 256 "$@"; } else sha256() { sha256sum "$@"; }; fi
stamp=$(printf '%s\n' "${PACKAGES[@]}" | sha256 | cut -d' ' -f1)

if [ "$(cat "$PACKAGES_DIR/.stamp" 2>/dev/null)" != "$stamp" ]; then
    rm -rf "$PACKAGES_DIR"
    mkdir -p "$PACKAGES_DIR/wheels"
    for package in "${PACKAGES[@]}"; do
        read -r name version url hash <<<"$package"
        wheel="$PACKAGES_DIR/wheels/$(basename "$url")"
        echo "Downloading $name $version"
        curl --fail --location --silent --show-error --retry 3 -o "$wheel" "$url"
        echo "$hash  $wheel" | sha256 -c - >/dev/null || { echo "error: checksum mismatch for $url" >&2; exit 1; }
        "$PYTHON" -m zipfile -e "$wheel" "$PACKAGES_DIR"
    done
    echo "$stamp" > "$PACKAGES_DIR/.stamp"
fi

export PYTHONPATH="$PWD/python:$PWD/$PACKAGES_DIR"
export PYTHONDONTWRITEBYTECODE=1
"$PYTHON" --version
"$PYTHON" -m unittest discover --start-directory tests "$@"
