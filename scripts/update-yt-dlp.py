#!/usr/bin/env python3
"""Updates the yt-dlp, yt-dlp-ejs and certifi pins in scripts/bootstrap-python.sh from PyPI.

- yt-dlp: the latest release (or the version given with --yt-dlp).
- yt-dlp-ejs: the version that yt-dlp release pins (`yt-dlp-ejs==` in its metadata), as the app
  runs yt-dlp's challenge solver from it (python/dolphin_jsc.py).
- certifi: the latest release, for its CA certificates, along with a new yt-dlp.

Nothing changes while the pinned yt-dlp is the one wanted.

Each wheel is downloaded and checked against the SHA-256 PyPI lists for it, and its URL and hash
replace the old ones. Changing the script changes its hash, which is the bootstrap's stamp, so the
next `just bootstrap` (and every build) picks the new packages up.

Prints a Markdown summary of what changed (nothing if nothing did) and, with --github-output,
writes `changed`, `title` and `body` for the update workflow (.github/workflows/update-yt-dlp.yml).
Standard library only.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import sys
import urllib.request

BOOTSTRAP = pathlib.Path(__file__).resolve().parent / 'bootstrap-python.sh'
PYPI = 'https://pypi.org/pypi'

# A pin in the PACKAGES array: "name version url sha256"
PIN = re.compile(r'^(?P<indent>\s*)"(?P<name>[A-Za-z0-9._-]+) (?P<version>\S+) (?P<url>\S+) (?P<sha256>[0-9a-f]{64})"$',
                 re.MULTILINE)


def fetch(url):
    request = urllib.request.Request(url, headers={'User-Agent': 'dolphin-update-yt-dlp'})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def release(name, version=None):
    """PyPI's JSON for a release: the latest one, or the given version."""
    path = f'{name}/{version}' if version else name
    return json.loads(fetch(f'{PYPI}/{path}/json'))


def wheel(data):
    """(url, sha256) of a release's pure-Python wheel, after checking the download's hash."""
    name, version = data['info']['name'], data['info']['version']
    wheels = [file for file in data['urls']
              if file['packagetype'] == 'bdist_wheel' and file['filename'].endswith('-py3-none-any.whl')
              and not file.get('yanked')]
    if len(wheels) != 1:
        sys.exit(f'error: expected one pure-Python wheel for {name} {version}, found {len(wheels)}')
    url, sha256 = wheels[0]['url'], wheels[0]['digests']['sha256']
    if hashlib.sha256(fetch(url)).hexdigest() != sha256:
        sys.exit(f'error: checksum mismatch for {url}')
    return url, sha256


def pinned_ejs_version(data):
    """The yt-dlp-ejs version a yt-dlp release requires."""
    versions = set()
    for requirement in data['info'].get('requires_dist') or []:
        match = re.match(r'yt-dlp-ejs\s*==\s*([^\s;,]+)', requirement)
        if match:
            versions.add(match.group(1))
    if len(versions) != 1:
        sys.exit(f'error: expected yt-dlp {data["info"]["version"]} to pin one yt-dlp-ejs version, found {sorted(versions) or "none"}')
    return versions.pop()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--yt-dlp', metavar='VERSION', help='pin this yt-dlp version instead of the latest')
    parser.add_argument('--github-output', metavar='PATH', help='append changed/title/body outputs to this file')
    args = parser.parse_args()

    script = BOOTSTRAP.read_text()
    current = {match['name']: match for match in PIN.finditer(script)}
    for name in ('yt-dlp', 'yt-dlp-ejs', 'certifi'):
        if name not in current:
            sys.exit(f'error: no pin for {name} in {BOOTSTRAP}')

    yt_dlp = release('yt-dlp', args.yt_dlp)
    releases = {
        'yt-dlp': yt_dlp,
        'yt-dlp-ejs': release('yt-dlp-ejs', pinned_ejs_version(yt_dlp)),
        'certifi': release('certifi'),
    }

    # Only a new yt-dlp makes an update; certifi, which changes less often, comes along with it.
    if yt_dlp['info']['version'] == current['yt-dlp']['version']:
        releases = {}

    changes = []
    for name, data in releases.items():
        old = current[name]
        version = data['info']['version']
        if version == old['version']:
            continue
        url, sha256 = wheel(data)
        script = script.replace(old.group(0), f'{old["indent"]}"{name} {version} {url} {sha256}"')
        changes.append((name, old['version'], version))

    if changes:
        BOOTSTRAP.write_text(script)

    versions = {name: data['info']['version'] for name, data in releases.items()}
    title = f'Update yt-dlp to {versions["yt-dlp"]}' if changes else ''
    body = '\n'.join(
        [f'- **{name}** {old} → {new} ([release](https://pypi.org/project/{name}/{new}/))' for name, old, new in changes]
        + ['', f'yt-dlp {versions["yt-dlp"]} pins yt-dlp-ejs {versions["yt-dlp-ejs"]}, the challenge solver '
               'that `dolphin_jsc.py` runs in JavaScriptCore.',
           '', 'Opened by the *Update yt-dlp* workflow (`scripts/update-yt-dlp.py`), which turns on auto-merge: '
               'this merges, and uploads to TestFlight, once the required checks pass. To hold it, turn '
               'auto-merge off on this pull request.']
    ) if changes else ''

    if changes:
        print(f'# {title}\n\n{body}')
    else:
        print(f'yt-dlp {yt_dlp["info"]["version"]} is already pinned.')

    if args.github_output:
        with open(args.github_output, 'a') as output:
            output.write(f'changed={"true" if changes else "false"}\n')
            output.write(f'title={title}\n')
            output.write(f'body<<DOLPHIN_EOF\n{body}\nDOLPHIN_EOF\n')


if __name__ == '__main__':
    main()
