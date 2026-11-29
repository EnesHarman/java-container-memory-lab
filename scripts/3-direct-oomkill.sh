#!/usr/bin/env bash
# Scenario 3: direct buffers grow outside the heap until the kernel kills the container.
source "$(dirname "$0")/lib.sh"
save_output direct-oomkill
C=oomlab-direct
cleanup $C

run docker run -d --name $C -m 256m --memory-swap=256m $IMAGE \
  java -Xmx128m -XX:MaxDirectMemorySize=1g App direct-oomkill >/dev/null
report $C 8
cleanup $C
