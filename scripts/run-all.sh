#!/usr/bin/env bash
# Build the image and run every scenario in order. Output: results/<scenario>.txt
set -e
cd "$(dirname "$0")/.."

rm -f results/summary.txt
echo "\$ docker build -t jvm-oomkill-lab ."
docker build -q -t jvm-oomkill-lab . >/dev/null

./scripts/1-flags.sh
./scripts/2-heap-oom.sh
./scripts/3-direct-oomkill.sh
./scripts/4-threads-oomkill.sh
./scripts/5-no-leak-budget.sh
./scripts/6-nmt.sh
./scripts/8-arenas.sh

# Optional stretch: only if kind and kubectl are installed.
if command -v kind >/dev/null && command -v kubectl >/dev/null; then
  ./scripts/7-k8s.sh
else
  echo "kind/kubectl not found, skipping scripts/7-k8s.sh"
fi

echo
echo "=== summary ==="
cat results/summary.txt
echo
echo "Done. Results are in results/"
ls -1 results/
