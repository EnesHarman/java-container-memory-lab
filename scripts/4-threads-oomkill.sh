#!/usr/bin/env bash
# Scenario 4: thread stacks are native memory too. Enough threads with full stacks -> OOMKilled.
# MALLOC_ARENA_MAX=2 so the result is about stacks only (per-thread malloc arenas are scenario 8).
source "$(dirname "$0")/lib.sh"
save_output threads-oomkill
C=oomlab-threads
cleanup $C

run docker run -d --name $C -m 256m --memory-swap=256m -e MALLOC_ARENA_MAX=2 $IMAGE \
  java -Xmx64m -Xss1m App threads-oomkill >/dev/null
report $C 8
cleanup $C
