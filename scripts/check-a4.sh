#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for file in modules/*/*.sh tests/a4/*.sh; do
    busybox sh -n "$file"
    sh -n "$file"
done
shellcheck -s sh -S error modules/*/*.sh tests/a4/*.sh
busybox sh tests/a4/test-boot-retry.sh modules/a4_media_rm_compat/a4-ram-guard.sh
python3 -B -m unittest discover -s tests/a4 -p 'test_*.py'
python3 -B scripts/package_a4.py
python3 -B scripts/package_a4.py --verify
