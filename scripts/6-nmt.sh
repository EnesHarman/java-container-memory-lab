#!/usr/bin/env bash
# Scenario 6: scenario 5b with Native Memory Tracking. Compare what the JVM accounts for
# (NMT "committed") with what the kernel charges to the container (docker stats / memory.current).
source "$(dirname "$0")/lib.sh"
save_output nmt
C=oomlab-nmt
cleanup $C

run docker run -d --name $C -m 512m --memory-swap=512m -e MALLOC_ARENA_MAX=2 $IMAGE \
  java -XX:MaxRAMPercentage=60 -Xss256k -XX:NativeMemoryTracking=summary App no-leak-budget >/dev/null

if ! wait_steady $C 10; then
  echo "container died before reaching steady state"
  report $C 10 nowait
  cleanup $C
  exit 1
fi
docker logs --tail 3 $C 2>&1
echo

echo "### NMT summary"
run docker exec $C jcmd 1 VM.native_memory summary
echo

echo "### docker stats"
run docker stats --no-stream $C
echo
echo "\$ docker exec $C cat /sys/fs/cgroup/memory.current"
current=$(docker exec $C cat /sys/fs/cgroup/memory.current)
echo "$current ($((current / 1048576)) MB)"
echo

report $C 3 nowait
cleanup $C
