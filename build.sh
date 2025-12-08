#!/bin/bash
set -e

echo "🦀 Building pons-core-wasm..."

# SIMD 빌드 옵션
SIMD_FLAGS=""
FEATURES=""

if [ "$ENABLE_SIMD" = "1" ]; then
    echo "⚡ SIMD mode enabled"
    SIMD_FLAGS="-C target-feature=+simd128"
    FEATURES="--features simd"
fi

# 1. WASM 빌드 (wasm-pack)
echo "📦 Running wasm-pack build..."
RUSTFLAGS="$SIMD_FLAGS" wasm-pack build --target web --release --out-dir pkg $FEATURES

# 2. wasm-opt 최적화 (Binaryen 필요)
if command -v wasm-opt &> /dev/null; then
    echo "⚡ Optimizing with wasm-opt..."
    wasm-opt pkg/pons_core_wasm_bg.wasm \
        -O4 \
        --strip-debug \
        --strip-producers \
        --strip-target-features \
        -o pkg/pons_core_wasm_bg.wasm
else
    echo "⚠️  wasm-opt not found. Skipping optimization."
    echo "   Install: cargo install wasm-opt (or install binaryen)"
fi

# 3. wasm-gc (미사용 코드 제거)
if command -v wasm-gc &> /dev/null; then
    echo "🧹 Running wasm-gc..."
    wasm-gc pkg/pons_core_wasm_bg.wasm
else
    echo "⚠️  wasm-gc not found. Skipping."
    echo "   Install: cargo install wasm-gc"
fi

# 4. 결과 출력
echo ""
echo "✅ Build complete!"
echo "📁 Output: pkg/"

if [ "$ENABLE_SIMD" = "1" ]; then
    echo "🚀 SIMD optimizations enabled"
fi

ls -lh pkg/*.wasm 2>/dev/null || true

echo ""
echo "📋 Usage:"
echo "  Standard build: ./build.sh"
echo "  SIMD build:     ENABLE_SIMD=1 ./build.sh"
echo "  Publish:        cd pkg && npm publish"
