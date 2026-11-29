import java.lang.management.GarbageCollectorMXBean;
import java.lang.management.ManagementFactory;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.locks.LockSupport;

/**
 * jvm-oomkill-lab: one app, one scenario per CLI argument.
 *
 *   java App flags | heap-oom | direct-oomkill | threads-oomkill | no-leak-budget | workers [N]
 */
public class App {

    static final long MB = 1024 * 1024;

    // Keep references here so nothing we allocate is ever garbage collected.
    static final List<Object> KEEP = new ArrayList<>();

    public static void main(String[] args) throws Exception {
        String scenario = args.length > 0 ? args[0] : "flags";
        printStartupInfo(scenario);

        switch (scenario) {
            case "flags"           -> { /* startup info is all we need */ }
            case "heap-oom"        -> heapOom();
            case "direct-oomkill"  -> directOomKill();
            case "threads-oomkill" -> threadsOomKill();
            case "no-leak-budget"  -> noLeakBudget();
            case "workers"         -> workers(args.length > 1 ? Integer.parseInt(args[1]) : 100);
            default -> {
                System.out.println("unknown scenario: " + scenario);
                System.exit(2);
            }
        }
    }

    // ---------------------------------------------------------------- startup

    static void printStartupInfo(String scenario) throws Exception {
        Runtime rt = Runtime.getRuntime();
        List<String> gcs = ManagementFactory.getGarbageCollectorMXBeans().stream()
                .map(GarbageCollectorMXBean::getName).toList();
        Path cgroupMax = Path.of("/sys/fs/cgroup/memory.max");
        String limit = Files.exists(cgroupMax) ? Files.readString(cgroupMax).trim() : "(not present)";
        if (limit.matches("\\d+")) {
            limit += " bytes (" + Long.parseLong(limit) / MB + " MB)";
        }

        System.out.println("=== scenario: " + scenario + " ===");
        System.out.println("max heap (Runtime.maxMemory): " + rt.maxMemory() / MB + " MB");
        System.out.println("available processors:        " + rt.availableProcessors());
        System.out.println("garbage collectors:          " + gcs);
        System.out.println("cgroup memory.max:           " + limit);
        String arenas = System.getenv("MALLOC_ARENA_MAX");
        System.out.println("MALLOC_ARENA_MAX:            "
                + (arenas != null ? arenas : "(not set: glibc default, up to 8 x host CPUs)"));
        System.out.println();
    }

    // ---------------------------------------------------------------- 2. heap-oom

    // The "real" Java OOM: the heap hits -Xmx, the JVM throws, the process exits by itself.
    static void heapOom() throws InterruptedException {
        List<byte[]> list = new ArrayList<>();
        while (true) {
            list.add(new byte[8 * (int) MB]);
            System.out.println("allocated " + list.size() * 8 + " MB on heap | " + usage());
            Thread.sleep(50);
        }
    }

    // ---------------------------------------------------------------- 3. direct-oomkill

    // Direct buffers live outside the heap. -Xmx does not limit them, the cgroup does.
    static void directOomKill() throws InterruptedException {
        List<ByteBuffer> buffers = new ArrayList<>();
        while (true) {
            buffers.add(ByteBuffer.allocateDirect(16 * (int) MB)); // zeroed, so the pages are really used
            System.out.println("allocated " + buffers.size() * 16 + " MB direct | " + usage());
            Thread.sleep(100);
        }
    }

    // ---------------------------------------------------------------- 4. threads-oomkill

    // Every thread gets its own native stack (-Xss). Filling it makes those stack pages real memory.
    static void threadsOomKill() throws InterruptedException {
        int total = 0;
        while (true) {
            startParkedThreads(25);
            total += 25;
            System.out.println("started " + total + " threads (stacks filled) | " + usage());
            Thread.sleep(200);
        }
    }

    // ---------------------------------------------------------------- 5. no-leak-budget

    // A normal service: a cache on the heap, some Netty-style direct buffers, a worker pool.
    // Nothing grows after startup. Whether it survives only depends on the heap setting.
    static void noLeakBudget() throws InterruptedException {
        long max = Runtime.getRuntime().maxMemory();

        // 1) Long-lived heap data (a cache) up to ~85% of max heap.
        long target = (long) (max * 0.85);
        long cached = 0;
        while (heapUsedBytes() < target) {
            KEEP.add(new byte[(int) MB]);
            cached += MB;
            if (cached % (32 * MB) == 0) {
                System.out.println("cache: " + cached / MB + " MB | " + usage());
            }
        }
        System.out.println("cache filled: " + cached / MB + " MB of " + max / MB + " MB max heap | " + usage());

        // 2) A fixed pool of direct buffers (like Netty).
        for (int i = 0; i < 4; i++) {
            KEEP.add(ByteBuffer.allocateDirect(16 * (int) MB));
            System.out.println("allocated " + (i + 1) * 16 + " MB direct | " + usage());
        }

        // 3) A worker pool with moderate stack use (each worker fills its -Xss stack).
        for (int i = 0; i < 4; i++) {
            startParkedThreads(50);
            System.out.println("started " + (i + 1) * 50 + " worker threads | " + usage());
        }

        // 4) Steady state: nothing is allocated any more.
        steady();
    }

    // ---------------------------------------------------------------- 8. workers (malloc arenas)

    // Only a worker pool and a tiny heap. Run it with and without MALLOC_ARENA_MAX to see
    // native memory that the JVM's own accounting (NMT) does not show.
    static void workers(int n) throws InterruptedException {
        for (int started = 0; started < n; ) {
            int batch = Math.min(25, n - started);
            startParkedThreads(batch);
            started += batch;
            System.out.println("started " + started + " worker threads | " + usage());
        }
        steady();
    }

    /** Prints a status line every 5 s forever. Scripts wait for "steady t=<n>s". */
    static void steady() throws InterruptedException {
        for (int sec = 0; ; sec += 5) {
            System.out.println("steady t=" + sec + "s, threads " + Thread.activeCount() + " | " + usage());
            Thread.sleep(5000);
        }
    }

    // ---------------------------------------------------------------- helpers

    /**
     * Starts {@code count} threads. Each one recurses until its stack is full (StackOverflowError),
     * so every page of its -Xss stack has been touched and is now real memory, then parks forever.
     * Touched stack pages are not given back when the stack unwinds.
     */
    static void startParkedThreads(int count) throws InterruptedException {
        CountDownLatch ready = new CountDownLatch(count);
        for (int i = 0; i < count; i++) {
            Thread t = new Thread(() -> {
                try {
                    recurse(0);
                } catch (StackOverflowError e) {
                    ready.countDown();
                }
                while (true) LockSupport.park();
            });
            t.setDaemon(true);
            t.start();
        }
        ready.await();
    }

    static long recurse(long n) {
        return recurse(n + 1) + n;
    }

    static long heapUsedBytes() {
        Runtime rt = Runtime.getRuntime();
        return rt.totalMemory() - rt.freeMemory();
    }

    static long heapUsedMb() {
        return heapUsedBytes() / MB;
    }

    /** What the JVM thinks (heap) next to what the kernel counts against the limit (whole container). */
    static String usage() {
        String s = "heap used " + heapUsedMb() + " MB";
        try {
            long current = Long.parseLong(Files.readString(Path.of("/sys/fs/cgroup/memory.current")).trim());
            s += " | container " + current / MB + " MB";
            String max = Files.readString(Path.of("/sys/fs/cgroup/memory.max")).trim();
            if (max.matches("\\d+")) {
                long limit = Long.parseLong(max);
                s += " / " + limit / MB + " MB (" + current * 100 / limit + "%)";
            }
        } catch (Exception e) {
            // not in a cgroup v2 container
        }
        return s;
    }
}
