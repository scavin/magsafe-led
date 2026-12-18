#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"

cd "${ROOT_DIR}"
echo "Building release binaries (arm64)..."
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
mkdir -p "${DIST_DIR}"

cp "${BIN_DIR}/magsafe-led" "${DIST_DIR}/magsafe-led"
cp "${BIN_DIR}/magsafe-led-helper" "${DIST_DIR}/magsafe-led-helper"
cp "${BIN_DIR}/magsafe-led-demo" "${DIST_DIR}/magsafe-led-demo"
cp "${BIN_DIR}/magsafe-led-api" "${DIST_DIR}/magsafe-led-api"
cp "${BIN_DIR}/magsafe-led-mcp" "${DIST_DIR}/magsafe-led-mcp"

(
  cd "${DIST_DIR}"
  shasum -a 256 magsafe-led magsafe-led-helper magsafe-led-demo magsafe-led-api magsafe-led-mcp > SHA256SUMS.txt
)

echo "Build complete. Artifacts and SHA-256 checksums:"
cat "${DIST_DIR}/SHA256SUMS.txt"
