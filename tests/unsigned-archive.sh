#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
unset DEVELOPMENT_TEAM
exec bash scripts/archive.sh "${MOTH_SCRATCH:?}/beta"
