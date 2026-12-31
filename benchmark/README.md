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
| `crystal run --release benchmark/json_params.cr` | String maps and mixed JSON objects with a Boolean field in different positions |
| `crystal run --release benchmark/json_response.cr` | Buffered JSON responses and direct serialization to the response IO |

The JSON parameter benchmark includes 30 and 33 string fields. For objects up to 4 KiB, the parser validates the entire string map before allocating any keys or values. It remembers the first 32 pairs of offsets on the stack and rereads any remaining pairs. Mixed values, nested objects, escapes and non-ASCII strings use `JSON.parse`.

The request benchmark also accepts `-Dbench_global_filter` or `-Dbench_path_filter` for filter dispatch.

## Reading the results

- Times are elapsed time divided by the number of operations. With multiple workers this measures aggregate throughput. Measure individual client latencies separately.
- Bytes per request come from the GC's cumulative allocation counter. Peak resident memory and GC frequency can change independently. Keep heap settings consistent between runs.
- The Crystal microbenchmarks above omit network I/O. Verify changes over HTTP with representative request sizes and concurrency. In particular, JSON written directly to a response can flush headers earlier, and a file served from the OS cache behaves differently from a cold read.

## HTTP measurements

Build the server in release mode and start it in a separate terminal. Use the loopback address printed by the server in place of `127.0.0.1:PORT`. The client requires Go and only uses the standard library.

```sh
crystal build --release benchmark/server.cr -o /tmp/kemal-server
go build -o /tmp/kemal-load benchmark/load.go
/tmp/kemal-server
```

```sh
/tmp/kemal-load -addr 127.0.0.1:PORT -connections 16 -depth 4
/tmp/kemal-load -addr 127.0.0.1:PORT -connections 256 -depth 1
```

The columns are connections, pipeline depth, measured requests, requests per second, p50 and p99 in microseconds. Each connection warms up for at least 10% of its measured batches. The client sends the next batch after reading the last response of the current batch. Latencies start before writing the batch and end after reading each full response. Use depth 1 for individual request latency. This closed-loop test includes client scheduling and loopback overhead and does not simulate a fixed arrival rate.

Compare throughput at 16 × 4 and p99 at 256 × 1. Alternate revisions, restarting the server for each run. Keep the client, CPU and GC settings fixed. Check CPU time and peak resident memory alongside throughput.

For allocations, use the unweighted mean of the first parameterized GET, query GET and JSON POST in `requests.cr`. The JSON body is a small string map. Also run `crystal run --release -Dbench_wire benchmark/requests.cr` to include HTTP request parsing from a memory buffer and a mixed, nested JSON example. These additional cases omit socket I/O and the server connection loop.

### When responses can share a write

By default Kemal flushes responses synchronously. Set `Kemal.config.pipeline_responses = true` before `Kemal.run` to enable batching, or build the benchmark server with `-Dbench_pipeline` to measure it.

Kemal's built-in server can combine the final writes of consecutive HTTP/1.1 responses on a plain TCP connection. This only applies when more bytes are already in the socket's input buffer. An independent writer fiber can flush the first response if the next request is incomplete or its handler yields. No timer waits for another request. The socket buffer bounds the amount of pending output.

A CPU-bound handler that runs without yielding can delay the preceding response on the same pipeline. Explicit response flushes, TLS and custom servers are unaffected. Measure depth 1 separately to see behavior without pipelining.
