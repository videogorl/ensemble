#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

toolchain="${ENSEMBLE_WASM_TOOLCHAIN:-$HOME/agent-builds/ensemble-pr126/toolchain}"
binaryen="${ENSEMBLE_BINARYEN:-$HOME/agent-builds/ensemble-pr126/binaryen-version_134.a/bin}"
swift="$toolchain/swift-6.4.4.xctoolchain/usr/bin/swift"
flags=(--swift-sdks-path "$toolchain/sdks" --swift-sdk swift-6.4.4-RELEASE_wasm -c release)

"$swift" build "${flags[@]}" \
  -Xswiftc -Xclang-linker -Xswiftc -mexec-model=reactor \
  -Xlinker --export=probe_alloc -Xlinker --export=probe_free -Xlinker --export=probe_run
build_dir=$("$swift" build "${flags[@]}" --show-bin-path)
mkdir -p public
"$binaryen/wasm-opt" -O "$build_dir/RulesProbe.wasm" -o public/rules.wasm
