# jvm-oomkill-lab

A small, reproducible Docker lab for the article
**"Why Your Java Service Gets OOMKilled in Kubernetes (And It's Not Always a Memory Leak)"**.

One plain Java 21 app (`src/App.java`) and one shell script per scenario. Each script prints the exact
`docker run` command, runs it, then prints the last log lines, the exit code and the `OOMKilled` flag.
All output is saved to `results/<scenario>.txt`.

## Prerequisites

- Docker with cgroup v2 (Docker Desktop, OrbStack or a recent Linux).
  Check with `docker info --format '{{.CgroupVersion}}'` → `2`.
- bash
- Optional, for the Kubernetes part: [kind](https://kind.sigs.k8s.io/) and kubectl.

No local Java is needed: the image is `eclipse-temurin:21-jdk` and `App.java` is compiled with `javac`
during `docker build`.

## Run

```bash
./scripts/run-all.sh            # build the image + every scenario, in order
```

Or build once and run one scenario:

```bash
docker build -t jvm-oomkill-lab .
./scripts/1-flags.sh
./scripts/2-heap-oom.sh
./scripts/3-direct-oomkill.sh
./scripts/4-threads-oomkill.sh
./scripts/5-no-leak-budget.sh
./scripts/6-nmt.sh
./scripts/8-arenas.sh           # glibc malloc arenas: NMT vs kernel, with and without MALLOC_ARENA_MAX
./scripts/7-k8s.sh              # optional, creates and deletes a kind cluster (KEEP_CLUSTER=1 to keep it)
```

Rules every script follows:

- `--memory-swap` is always equal to `--memory`. Otherwise Docker allows swap, and the container
  may slow down instead of getting killed.
- No `--rm`: the container must still exist for `docker inspect` afterwards. The scripts remove their
  containers at the end (and at the start, in case an earlier run was interrupted).

## Results

Measured on: macOS + OrbStack 2.0.5 (Docker 28.5.2, Linux 6.17 arm64 VM, 10 CPUs, 8 GB, cgroup v2),
Temurin 21.0.13.

| # | Scenario | Container / JVM flags | Expected | Actual |
|---|----------|-----------------------|----------|--------|
| 1 | `flags` | `-m 256m` | heap = 25% of limit | max heap **121 MB**: 50%, not 25% (small-container rule, see notes) · Serial GC |
| 1 | `flags` | `-m 512m` | 25% | max heap **123 MB** · Serial GC (`Copy`, `MarkSweepCompact`) · 10 CPUs |
| 1 | `flags` | `-m 1g` | 25% | max heap **247 MB** · Serial GC |
| 1 | `flags` | `-m 2g --cpus=2` | 25%, G1 | max heap **512 MB** · **G1** · 2 CPUs |
| 2 | `heap-oom` | 512m, `-Xmx128m` | `OutOfMemoryError: Java heap space`, not OOMKilled | ✅ exception + stack trace, exit **1**, OOMKilled **false** |
| 3 | `direct-oomkill` | 256m, `-Xmx128m -XX:MaxDirectMemorySize=1g` | 137, OOMKilled, no exception | ✅ killed after 208 MB direct (heap used: 2 MB), exit **137**, OOMKilled **true** |
| 4 | `threads-oomkill` | 256m, `-Xmx64m -Xss1m` | 137, OOMKilled | ✅ killed after 75 threads, exit **137**, OOMKilled **true** |
| 5a | `no-leak-budget` | 512m, `MaxRAMPercentage=80` | OOMKilled | ✅ killed while starting workers, exit **137**, OOMKilled **true** |
| 5b | `no-leak-budget` | 512m, `MaxRAMPercentage=60` | survives, steady | ✅ steady at 426–488 MB of 512 MB over several runs, status **running**, OOMKilled **false** |
| 5c | `no-leak-budget` | 512m, `MaxRAMPercentage=60`, **default glibc malloc** | (extra run) | killed after the first 50 workers, exit **137**, OOMKilled **true** |
| 6 | `nmt` | 5b + `-XX:NativeMemoryTracking=summary` | NMT total ≈ container usage | ✅ NMT committed **450 MB**, `memory.current` **453 MB**, `docker stats` **446 MiB** |
| 7 | k8s (optional) | Pod running 5a, `limits.memory: 512Mi` | restarts, `OOMKilled`, 137 | ✅ `RESTARTS 2`, `Last State: Terminated / Reason: OOMKilled / Exit Code: 137` |

The full output of each run is in `results/`.

## Output format

Every progress line shows what the JVM sees next to what the kernel counts:

```
allocated 96 MB direct | heap used 2 MB | container 205 / 256 MB (80%)
```

`container` is `/sys/fs/cgroup/memory.current`, the number the kernel compares against `memory.max`.
Every run ends with a `>>>` verdict line (OOMKilled, still running, or the JVM exited by itself), and
`run-all.sh` prints a summary table from `results/summary.txt`.

## What each scenario shows

1. **flags**: The JVM reads the cgroup limit (`cgroup memory.max` matches the `-m` value), and the
   default heap is a percentage of it, not of the host's 8 GB. The GC choice depends on the container:
   with fewer than 2 CPUs or less than ~1792 MB, the JVM is not "server class" and picks **Serial**.
   Only `-m 2g --cpus=2` gets **G1**. `-Xlog:os+container=trace` shows the values the JVM detected
   (CPU quota 200000/100000 → 2 CPUs, memory limit 536870912).
2. **heap-oom**: The "real" Java OOM. The heap hits `-Xmx`, the JVM throws
   `java.lang.OutOfMemoryError: Java heap space` with a stack trace, and the process exits by itself
   (exit 1). The kernel never gets involved: container memory was only 156 MB of 512 MB.
3. **direct-oomkill**: `ByteBuffer.allocateDirect` memory is outside the heap. `-Xmx128m` doesn't
   limit it, and `MaxDirectMemorySize=1g` is above the container limit. The heap stays at 2 MB, the
   container grows by 16 MB per step, and the kernel kills it at the 256 MB limit. **No exception, no
   stack trace**: the logs just stop.
4. **threads-oomkill**: Every thread has its own native stack. Each thread recurses until its stack is
   full (it catches the `StackOverflowError`), so every page of its 1 MB `-Xss` stack is real memory,
   then it parks. The heap stays at 1–3 MB and the container is killed.
5. **no-leak-budget**: The key scenario. A "normal" service: a cache filled to ~85% of the max heap,
   64 MB of direct buffers (like Netty), 200 worker threads with 256 KB stacks, then nothing changes.
   **Nothing leaks.** The only difference between 5a and 5b is `MaxRAMPercentage`:
   - 80% → max heap 396 MB. Heap + 64 MB direct already fills the container, so it's killed before
     all workers have started.
   - 60% → max heap 297 MB. Heap + direct + stacks + JVM overhead fit, and memory stays flat.
6. **nmt**: Native Memory Tracking explains where the 5b container's memory goes:
   `Java Heap` 308 MB committed, `Other` 64 MB (the direct buffers), `Thread` 51 MB (213 threads),
   `Shared class space` 13 MB, `Code` 7.5 MB. The total (450 MB) matches what the kernel charges the
   container (453 MB). (`docker stats` shows a little less because it subtracts inactive page cache.)
8. **arenas**: The same 100 workers with a 64 MB heap, in a 1g container (so nothing is killed), once
   with default glibc malloc and once with `MALLOC_ARENA_MAX=2`. NMT's total stays about the same;
   `memory.current` does not. The difference is memory the JVM doesn't account for.

## Notes: what I had to tune, and why

- **`-Xss` is always set explicitly.** On arm64 (Apple Silicon, Graviton) the default thread stack is
  2 MB (`ThreadStackSize = 2040`); on x86_64 it is 1 MB. Setting it explicitly gives the same results on both.
- **Threads fill their stack with recursion until `StackOverflowError`**, instead of a fixed recursion
  depth. JIT-compiled frames are much smaller than interpreted ones, so a fixed depth uses a different
  amount of stack on every run. "Recurse until full" always touches the whole `-Xss` stack.
  Touched stack pages stay committed after the stack unwinds.
- **Scenario 4 dies at ~75 threads, not ~200 (256 MB / 1 MB).** The JVM baseline isn't zero, and
  every new thread also gets a glibc malloc arena (next point). To keep the logs readable,
  threads are started 25 at a time.
- **glibc malloc arenas: the hidden cost behind 5c.** glibc gives threads separate malloc arenas, up
  to `8 × CPUs`. It counts the CPUs of the host (10 here), not `--cpus` or the Kubernetes CPU limit.
  In this lab, 100 idle, parked threads used **183 MB** of container memory with default glibc and
  **28 MB** with `MALLOC_ARENA_MAX=2`. NMT shows the same numbers in both cases, because this memory is
  outside the JVM's own accounting. That's why:
  - 5a and 5b set `-e MALLOC_ARENA_MAX=2`, so the heap percentage is the only variable.
  - 5c runs 5b **without** it and is OOMKilled: the 50 first workers cost ~110 MB instead of ~13 MB.
    The often-recommended "60% is safe" was not safe here, without any leak.
  
  This is a common real-world fix (`MALLOC_ARENA_MAX=2`, or a different allocator such as jemalloc).
  The size of the effect depends on the CPU count and the glibc version; on a 64-core Kubernetes node
  it can be larger.
- **Small containers get 50%, not 25%.** With `-m 256m` the max heap is ~126 MB (`MaxHeapSize =
  132120576`). For small memory sizes HotSpot uses `MinRAMPercentage` (default 50) instead of
  `MaxRAMPercentage`. So a 256m and a 512m container get almost the same heap. `MinRAMPercentage` was
  added to the `PrintFlagsFinal` grep to show this.
- **`Runtime.maxMemory()` is a bit below `MaxHeapSize`.** With Serial GC it leaves out one survivor
  space (123 MB vs 128 MB at 512m).
- **`-Xlog:os+container=info` prints nothing on JDK 21.0.13**; the detected limits are only logged at
  `debug`/`trace`. The script uses `trace`.
- **5b margin.** 5b ran at 426–488 MB of 512 MB in different runs (the number includes some page cache,
  which varies). It survived every time, including with NMT and a `jcmd` attach.
  The heap grows from 254 to 291 MB while the workers start: that's garbage from the
  `StackOverflowError`s, and it stays below the max heap.
- **In 5a the container sits at ~511 MB for a moment before it's killed**: the kernel first reclaims
  page cache, then kills when only non-reclaimable (anonymous) memory is left.
- The progress lines print `container memory`, read from `/sys/fs/cgroup/memory.current`: the number
  the kernel compares against `memory.max`. Next to `heap used` it shows the gap between what Java
  sees and what gets the container killed.

## Kubernetes (optional)

`k8s/kind-config.yaml` creates a one-node kind cluster. `k8s/pod-no-leak-80.yaml` runs scenario 5a
with `resources.limits.memory: 512Mi`. `scripts/7-k8s.sh` creates the cluster, loads the local image
(`kind load docker-image`), applies the Pod, waits for two restarts, prints `kubectl get pod` and the
container section of `kubectl describe pod`, then deletes the cluster:

```
NAME         READY   STATUS      RESTARTS      AGE
no-leak-80   0/1     OOMKilled   2 (17s ago)   31s
...
    Last State:     Terminated
      Reason:       OOMKilled
      Exit Code:    137
```

## Layout

```
Dockerfile              eclipse-temurin:21-jdk, javac App.java
src/App.java            the app, one scenario per CLI argument
scripts/lib.sh          shared helpers: run (print + run), report, wait_steady, cleanup
scripts/1..7-*.sh       one script per scenario
scripts/run-all.sh      everything in order
k8s/                    kind config + Pod manifest
results/                output of the last run
```
