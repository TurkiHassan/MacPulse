#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/build"
swiftc -swift-version 6 -target arm64-apple-macos13.0 \
  "$ROOT"/Sources/{SystemMetrics,CleanerEngine,ScheduleManager,L10n,ProcessControl,Simulators,DiskMap,ProjectArtifacts,ModelLibrary}.swift \
  "$ROOT/Tests/main.swift" -o "$ROOT/build/macpulse-tests"
# Everything under test sees this empty folder as the home folder, so real files are out of reach
export CFFIXED_USER_HOME="$(mktemp -d)"
export HOME="$CFFIXED_USER_HOME"
"$ROOT/build/macpulse-tests"
