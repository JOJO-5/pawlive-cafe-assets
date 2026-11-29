#!/usr/bin/env bash
# Thin bootstrap: fetch the real job script from the assets repo so iterating on it does not
# mean re-submitting a 5 KB inline script through the job API on every attempt.
set -uo pipefail
rm -rf /work/boot
git clone --depth 1 https://github.com/JOJO-5/pawlive-cafe-assets.git /work/boot 2>&1 | tail -1
cd /work/boot
echo "[boot] commit=$(git rev-parse --short HEAD)"
grep -n "height" daxiong-h3-api.json || true
exec bash /work/boot/h3_cafe_job.sh
