#!/bin/zsh
# Compiles and runs the folder List stack's tests.
set -euo pipefail
cd "${0:A:h}/.."
out="$(mktemp -d)/folder-list-tests"
swiftc -parse-as-library -o "$out" \
  Docky/Views/Tiles/FolderListLayout.swift \
  Docky/Views/Tiles/FolderItemInfo.swift \
  Docky/Views/Tiles/FileDrag.swift \
  scripts/tests/FolderListTests.swift
"$out"
