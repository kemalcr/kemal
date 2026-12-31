# Measuring Kemal request performance

Run from the repository root after installing the shards. Use the same Crystal version, dependencies, build flags and benchmark source on both revisions. For repeated runs, build each executable once with `crystal build --release`, then alternate the order of the two executables. Compare medians across several runs.

| Command | What it measures |
| --- | --- |
| `crystal run --release benchmark/requests.cr` | The handler chain with logging and static files disabled, including route cache churn and recovery |
| `crystal run --release -Dbench_prefix benchmark/requests.cr` | The same routes with middleware using `only` and `exclude` prefix rules |
| `crystal run --release -Dbench_bodies benchmark/requests.cr` | Additional fixed-length bodies arriving in 1 KiB fragments |
| `crystal run --release benchmark/route_cache.cr -- 4` | Shared route lookups from four workers on Crystal 1.21 or later. Omit `-- 4` for one worker |
| `crystal run --release benchmark/allowed_methods.cr` | The method probes used after a route miss |
| `crystal run --release benchmark/static_files.cr` | Filesystem access for a miss, a small file, a conditional request and a two-byte range |
| `crystal run --release benchmark/json_response.cr` | Buffered JSON responses and direct serialization to the response IO |

The request benchmark also accepts `-Dbench_global_filter` or `-Dbench_path_filter` for filter dispatch.

## Reading the results

- Times are elapsed time divided by the number of operations. With multiple workers this measures aggregate throughput. Measure individual client latencies separately.
- Bytes per request come from the GC's cumulative allocation counter. Peak resident memory and GC frequency can change independently. Keep heap settings consistent between runs.
- These benchmarks omit network I/O. Verify changes over HTTP with representative request sizes and concurrency. In particular, JSON written directly to a response can flush headers earlier, and a file served from the OS cache behaves differently from a cold read.
