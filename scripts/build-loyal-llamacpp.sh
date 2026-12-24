#!/usr/bin/env bash
# Builds "Loyal llama.cpp": llama.cpp at a fixed commit with the Mac half of the change Loyal AI publishes
# for Loyal 6GB (runtime/llama-cpp-explicit-post.patch in huggingface.co/LoyalAI/loyal-6gb, Apache 2.0).
# Drop it once llama.cpp reads "explicit-post" files itself.
#
#   scripts/build-loyal-llamacpp.sh             build dist/llama-TAG-bin-macos-arm64.tar.gz
#   scripts/build-loyal-llamacpp.sh --install   and use it in Ghost State on this Mac
#   scripts/build-loyal-llamacpp.sh puli [--install]
#                                               the same for Loyal's small Puli files (TQ1_G): the llama.cpp their
#                                               other change was made for, with that change fetched from their page
#
# Needs Xcode with the Metal Toolchain, and CMake (CMAKE=path if it isn't on the PATH).
set -euo pipefail
cd "$(dirname "$0")/.."

ENGINE=loyal
COMMIT=aa23e88153262ed1d7ee1270338546cec9e70700
TAG=b13699-loyal1
PATCH_URL=
if [ "${1:-}" = "puli" ]; then
  shift
  ENGINE=puli
  COMMIT=0e66caddc718cfabf35b7c04c4097a8cfa26eb4e   # b13449, the version Loyal made it for
  TAG=b13449-puli1
  PATCH_URL=https://huggingface.co/LoyalAI/Loyal-Puli-1.5-30B-GGUF/resolve/main/llama.cpp-puli-tq1g.patch
  PATCH_SHA=8768645b4a25667ac82f68e6b48031b299b0d65d005cde20ad3adad21164d265
fi
CMAKE="${CMAKE:-cmake}"
ROOT="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git init -q "$WORK/src"
git -C "$WORK/src" fetch -q --depth 1 https://github.com/ggml-org/llama.cpp "$COMMIT"
git -C "$WORK/src" checkout -q FETCH_HEAD
PATCH="$ROOT/scripts/loyal-explicit-post.patch"
if [ -n "$PATCH_URL" ]; then
  PATCH="$WORK/puli.patch"
  curl -fsSL "$PATCH_URL" -o "$PATCH"
  echo "$PATCH_SHA  $PATCH" | shasum -a 256 -c - >/dev/null || { echo "Loyal's change is not the one this script was made with." >&2; exit 1; }
fi
git -C "$WORK/src" apply "$PATCH"

# One program that needs nothing but macOS 14; the path remap keeps this Mac's folders out of it.
"$CMAKE" -S "$WORK/src" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
  -DCMAKE_C_FLAGS="-ffile-prefix-map=$WORK=." -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$WORK=." >/dev/null
"$CMAKE" --build "$WORK/build" -j "${JOBS:-6}" --target llama-server >/dev/null

OUT="$WORK/llama-$TAG"
mkdir -p "$OUT" dist
cp "$WORK/build/bin/llama-server" "$WORK/src/LICENSE" "$OUT/"
cp "$PATCH" "$OUT/"
if [ "$ENGINE" = "puli" ]; then curl -fsSL "${PATCH_URL%/*}/LICENSE-NAL.txt" -o "$OUT/LICENSE-NAL.txt"; fi
strip -S -x "$OUT/llama-server"
codesign --force --sign - "$OUT/llama-server"
"$OUT/llama-server" --version
tar -czf "dist/llama-$TAG-bin-macos-arm64.tar.gz" -C "$WORK" "llama-$TAG"
echo "Built dist/llama-$TAG-bin-macos-arm64.tar.gz"

if [ "${1:-}" = "--install" ]; then
  HOME_DIR="$HOME/.ghoststate/engines/$ENGINE"
  mkdir -p "$HOME_DIR/versions/$TAG"
  tar -xzf "dist/llama-$TAG-bin-macos-arm64.tar.gz" -C "$HOME_DIR/versions/$TAG"
  printf '{"tag":"%s","executable":"%s"}\n' "$TAG" "$HOME_DIR/versions/$TAG/llama-$TAG/llama-server" > "$HOME_DIR/current.json"
  echo "Installed in $HOME_DIR"
fi
