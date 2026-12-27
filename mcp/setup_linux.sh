#!/usr/bin/env bash
# Сборка ядра BlueSketch с 3D под Linux для MCP-сервера (без исходников OCCT):
# берёт готовый OCCT 7.8.1 с conda-forge, собирает core/ и кладёт библиотеки в mcp/lib/.
#   bash mcp/setup_linux.sh            (из корня проекта, где лежит core/)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OCCT="${OCCT_PREFIX:-$HOME/.cache/bluesketch-occt-7.8.1}"
if [ ! -f "$OCCT/lib/cmake/opencascade/OpenCASCADEConfig.cmake" ]; then
  python3 -m pip install -q zstandard
  tmp="$(mktemp -d)"
  curl -fsSL -o "$tmp/occt.conda" https://conda.anaconda.org/conda-forge/linux-64/occt-7.8.1-novtk_he2768ca_103.conda
  (cd "$tmp" && python3 -m zipfile -e occt.conda x)
  python3 - "$tmp/x" "$OCCT" <<'PY'
import sys, glob, tarfile, zstandard
src, dst = sys.argv[1], sys.argv[2]
with open(glob.glob(src + "/pkg-*.tar.zst")[0], "rb") as f:
    tarfile.open(fileobj=zstandard.ZstdDecompressor().stream_reader(f), mode="r|").extractall(dst, filter="data")
PY
  rm -rf "$tmp"
fi
cmake -S "$ROOT/core" -B "$ROOT/core/build" -DCMAKE_BUILD_TYPE=Release -DBS_OCCT_PREFIX="$OCCT" -DBS_BUILD_TESTS=OFF
cmake --build "$ROOT/core/build" -j"$(nproc)" --target bluesketch bs_occt
mkdir -p "$ROOT/mcp/lib"
cp "$ROOT"/core/build/lib{bluesketch,planegcs,bs_occt}.so "$ROOT/mcp/lib/"
for n in TKernel TKMath TKG2d TKG3d TKGeomBase TKBRep TKGeomAlgo TKTopAlgo TKPrim TKBO TKBool TKFillet TKOffset TKShHealing TKMesh TKHLR; do
  cp "$OCCT/lib/lib$n.so.7.8.1" "$ROOT/mcp/lib/lib$n.so.7.8"
done
python3 -m pip install -q numpy pillow
python3 "$ROOT/mcp/bluesketch_mcp.py" --call guide '{}' >/dev/null && echo "Готово: python3 mcp/bluesketch_mcp.py"
