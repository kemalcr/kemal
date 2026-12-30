# Run with `crystal run --release benchmark/requests.cr`.
# Add `-Dbench_global_filter` or `-Dbench_path_filter` to measure filter dispatch.
# Measure the handler chain without socket I/O or a load generator.
require "../src/kemal"

Kemal.config.logging = false
Kemal.config.serve_static = false
Kemal.config.env = "production"

get "/plain" { "OK" }
get "/items/:id" { |env| env.params.url["id"] }
get "/search" { |env| env.params.query["q"] }
post "/json" { |env| env.params.json["value"].as(String) }
post("/raw", &.params.raw_body)

# Compiling a filter registers FilterHandler, even if a runtime branch never
# runs. Keep the default benchmark free of that middleware.
{% if flag?(:bench_global_filter) %}
  before_all do |env|
    env.response.headers["X-Example"] = "ok"
  end
{% elsif flag?(:bench_path_filter) %}
  before_get "/items/:id" do |env|
    env.response.headers["X-Example"] = "ok"
  end
{% end %}

Kemal.config.setup
handler = HTTP::Server.build_middleware(Kemal.config.handlers)

def measure(handler, path, &)
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  [10_000, 300_000].each do |count|
    GC.collect
    collections = GC.prof_stats.gc_no
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do |i|
        output.clear
        response.reset
        handler.call(HTTP::Server::Context.new((yield i), response))
        response.close
        raise "unexpected response" unless response.status.ok? && output.to_slice[-2, 2] == "OK".to_slice
      end
    end
    bytes = GC.stats.total_bytes - allocated
    cycles = GC.prof_stats.gc_no - collections
    {% if flag?(:bench_global_filter) %}
      raise "global filter did not run" unless response.headers["X-Example"]? == "ok"
    {% elsif flag?(:bench_path_filter) %}
      filtered = response.headers["X-Example"]? == "ok"
      raise "unexpected path filter match" unless filtered == path.starts_with?("GET /items/")
    {% end %}
    next if count == 10_000

    printf "%-22s %8.1f ns/req %8.1f B/req %5d GCs per %d requests\n", path, elapsed.total_nanoseconds / count, bytes / count, cycles, count
  end
end

measure(handler, "GET /plain") { HTTP::Request.new("GET", "/plain") }
measure(handler, "GET /items/:id") { HTTP::Request.new("GET", "/items/OK") }
measure(handler, "GET /search") { HTTP::Request.new("GET", "/search?q=OK&limit=10") }
measure(handler, "POST /json") do
  HTTP::Request.new("POST", "/json", HTTP::Headers{"Content-Type" => "application/json; charset=utf-8"}, %({"value":"OK"}))
end

# Cycle through more paths than fit in the route cache.
paths = Array.new(8192) { |i| "/items/#{i}OK" }
measure(handler, "GET /items/ (8K IDs)") { |i| HTTP::Request.new("GET", paths[i % paths.size]) }

# Switch back to a reusable working set after the high-cardinality traffic.
measure(handler, "GET /items/ (256 IDs)") { |i| HTTP::Request.new("GET", paths[i % 256]) }

# Model a complete fixed-length request body in the connection buffer.
data = "a" * 1498 + "OK"
measure(handler, "POST /raw (1500 B)") do
  HTTP::Request.new("POST", "/raw", body: IO::Sized.new(IO::Memory.new(data), data.bytesize))
end
