#!/usr/bin/env bash
# Scenario 2: a real Java heap OOM. The JVM throws, the container is NOT OOMKilled.
source "$(dirname "$0")/lib.sh"
save_output heap-oom
C=oomlab-heap-oom
cleanup $C

run docker run -d --name $C -m 512m --memory-swap=512m $IMAGE \
  java -Xmx128m App heap-oom >/dev/null
report $C 12
cleanup $C
