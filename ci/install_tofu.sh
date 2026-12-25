#!/usr/bin/env bash
# Puts one pinned version of OpenTofu in $1. The download is refused unless its sha256 is the expected one.
set -euo pipefail
version=1.13.13 sha256=fd5382d25a14f19fd03c6190407bd1e940492b81cbf72c00a6d0743a0eba7068
mkdir -p "$1"
curl -fsSL --retry 3 -m 180 -o "$1/tofu.zip" "https://github.com/opentofu/opentofu/releases/download/v$version/tofu_${version}_linux_amd64.zip"
echo "$sha256  $1/tofu.zip" | sha256sum -c --quiet
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("tofu", sys.argv[2])' "$1/tofu.zip" "$1"
chmod +x "$1/tofu"; rm "$1/tofu.zip"
"$1/tofu" version | sed -n 1p
