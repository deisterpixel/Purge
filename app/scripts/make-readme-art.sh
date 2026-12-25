#!/bin/bash
# Renders the pictures in docs/ from the app's own views with sample data.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs
PURGE_ART="$PWD/docs" swift test --filter ReadmeArt
