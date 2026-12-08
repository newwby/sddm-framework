#!/usr/bin/env bash
# CI for the npm stack (run by the repo's ci.yml from the repo root).
# `npm test` must run the tests in tests/acceptance/.
set -euo pipefail
if [ -f package-lock.json ]; then npm ci; else npm install; fi
npm test
