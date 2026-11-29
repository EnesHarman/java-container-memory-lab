#!/usr/bin/env bash
# Scenario 1: the JVM reads the cgroup limit; default heap = 25% of it; GC depends on CPUs/memory.
source "$(dirname "$0")/lib.sh"
save_output flags
NO_SUMMARY=1   # six short runs, not interesting for the summary table
C=oomlab-flags
cleanup $C

for opts in "-m 256m" "-m 512m" "-m 1g" "-m 2g --cpus=2"; do
  mem=$(echo "$opts" | awk '{print $2}')
  echo "### docker run $opts"
  run docker run -d --name $C $opts --memory-swap=$mem $IMAGE java App flags >/dev/null
  report $C
  cleanup $C
done

# MinRAMPercentage is added to the grep: it is the percentage used for small containers (see 256m).
for mem in 256m 512m; do
  echo "### PrintFlagsFinal in a $mem container"
  run docker run -d --name $C -m $mem --memory-swap=$mem $IMAGE \
    sh -c 'java -XX:+PrintFlagsFinal -version 2>/dev/null | grep -E "MaxHeapSize|MaxRAMPercentage|MinRAMPercentage|UseContainerSupport"' >/dev/null
  report $C
  cleanup $C
done

# On JDK 21 "-Xlog:os+container=info" prints nothing; the detected limits are logged at trace level.
echo "### What the JVM detected: -Xlog:os+container=trace (512m, --cpus=2)"
run docker run -d --name $C -m 512m --memory-swap=512m --cpus=2 $IMAGE \
  java -Xlog:os+container=trace App flags >/dev/null
report $C 30
cleanup $C
