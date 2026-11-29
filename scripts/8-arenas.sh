#!/usr/bin/env bash
# Scenario 8: glibc malloc arenas. The same 100 workers, with and without MALLOC_ARENA_MAX=2.
# NMT reports about the same total both times; the kernel (memory.current) does not.
# 1g limit so neither run gets killed: here we only want to compare the numbers.
source "$(dirname "$0")/lib.sh"
save_output arenas

arena_run() {
  local name=$1; shift
  cleanup "$name"
  run docker run -d --name "$name" -m 1g --memory-swap=1g "$@" $IMAGE \
    java -Xmx64m -Xss256k -XX:NativeMemoryTracking=summary App workers 100 >/dev/null
  if wait_steady "$name" 10; then
    echo "--- JVM view vs kernel view ---"
    echo "NMT (what the JVM accounts for): $(docker exec "$name" jcmd 1 VM.native_memory summary | grep -m1 '^Total:')"
    local cur
    cur=$(docker exec "$name" cat /sys/fs/cgroup/memory.current)
    echo "memory.current (what the kernel charges): $((cur / 1048576)) MB"
  fi
  report "$name" 3 nowait
  cleanup "$name"
}

echo "### 8a: default glibc malloc (up to 8 arenas per host CPU)"
arena_run oomlab-arenas-default

echo "### 8b: MALLOC_ARENA_MAX=2"
arena_run oomlab-arenas-2 -e MALLOC_ARENA_MAX=2
