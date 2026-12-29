#!/usr/bin/env bash
# Runs gdblood's checks. `scripts/verify.sh --help` says how to run a part of them.
exec python3 "$(dirname "${BASH_SOURCE[0]}")/verify.py" "$@"
