#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="${BUILD_DIR:-.build}"
BENCH_BIN="$BUILD_DIR/benchmark_perf"
mkdir -p "$BUILD_DIR"

swiftc \
    -O -whole-module-optimization \
    -parse-as-library \
    Core/PerformanceSignposts.swift \
    Core/SMC.swift \
    Core/SMCSensorCache.swift \
    Core/TempHistoryStore.swift \
    Models/FanModels.swift \
    Models/TempRecord.swift \
    scripts/benchmark_perf.swift \
    -framework IOKit \
    -framework Foundation \
    -o "$BENCH_BIN"

"$BENCH_BIN"
