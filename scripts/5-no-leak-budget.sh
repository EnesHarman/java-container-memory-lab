#!/usr/bin/env bash
# Scenario 5: a service with NO leak. Same app, same 512m limit, only the heap percentage changes.
#   heap cache ~85% of max heap + 64 MB direct buffers + 200 threads (-Xss256k) + JVM overhead
#
# MALLOC_ARENA_MAX=2 is set in 5a and 5b so the heap setting is the only variable.
# 5c shows what happens to the "safe" 60% setting without it (see README: glibc malloc arenas).
source "$(dirname "$0")/lib.sh"
save_output no-leak-budget

budget_run() {
  local name=$1; shift
  cleanup "$name"
  run docker run -d --name "$name" -m 512m --memory-swap=512m "$@" >/dev/null
  if wait_steady "$name" 20; then
    echo "--- still running after 20s of steady state ---"
    echo "\$ docker stats --no-stream $name"
    docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}' "$name"
  fi
  report "$name" 10 nowait
  cleanup "$name"
}

echo "### 5a: -XX:MaxRAMPercentage=80"
budget_run oomlab-budget-80 -e MALLOC_ARENA_MAX=2 $IMAGE \
  java -XX:MaxRAMPercentage=80 -Xss256k App no-leak-budget

echo "### 5b: -XX:MaxRAMPercentage=60"
budget_run oomlab-budget-60 -e MALLOC_ARENA_MAX=2 $IMAGE \
  java -XX:MaxRAMPercentage=60 -Xss256k App no-leak-budget

echo "### 5c: -XX:MaxRAMPercentage=60, default glibc malloc (no MALLOC_ARENA_MAX)"
budget_run oomlab-budget-60-arenas $IMAGE \
  java -XX:MaxRAMPercentage=60 -Xss256k App no-leak-budget
