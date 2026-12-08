#!/usr/bin/env bash
# CI for the python stack (run by the repo's ci.yml from the repo root).
set -euo pipefail
python -m pip install --quiet --upgrade pip
if [ -f requirements.txt ]; then python -m pip install --quiet -r requirements.txt; fi
python -m pip install --quiet pytest
python -m pytest tests/acceptance
