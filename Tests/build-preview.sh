#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec ./Scripts/build.sh "${1:-$PWD/dist}" --preview
