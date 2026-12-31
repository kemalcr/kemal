# Run with `crystal run --release benchmark/requests.cr`.
# Add `-Dbench_global_filter` or `-Dbench_path_filter` to measure filter dispatch.
# Use `-Dbench_prefix` for middleware rules or `-Dbench_bodies` for fragmented bodies.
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

{% if flag?(:bench_bodies) %}
  expected_body = ""
  post "/fragmented" do |env|
    env.params.raw_body == expected_body ? "OK" : "wrong body"
  end
{% end %}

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

# Include a middleware with both matching and non-matching prefix rules.
{% if flag?(:bench_prefix) %}
  class PrefixGuard < Kemal::Handler
    only ["/items/*"]
    exclude ["/items/public/*"], "*"

    def call(env)
      env.response.headers["X-Match"] = "yes" if only_match?(env) && !exclude_match?(env)
      call_next(env)
    end
  end

  use PrefixGuard.new
{% end %}

Kemal.config.setup
handler = HTTP::Server.build_middleware(Kemal.config.handlers)

def measure(handler, path, iterations = 300_000, &)
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  [iterations // 30, iterations].each do |count|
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
    {% if flag?(:bench_prefix) %}
      matched = response.headers["X-Match"]? == "yes"
      raise "unexpected middleware match" unless matched == path.starts_with?("GET /items/")
    {% end %}
    next unless count == iterations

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

{% if flag?(:bench_bodies) %}
  private class FragmentedBody < IO::Memory
    def peek : Bytes
      bytes = super
      bytes[0, Math.min(1024, bytes.size)]
    end

    def read(slice : Bytes) : Int32
      super(slice[0, Math.min(1024, slice.size)])
    end
  end

  [8, 16, 24, 32, 48, 64, 128].each do |kib|
    size = kib * 1024
    expected_body = "a" * (size - 2) + "OK"
    measure(handler, "POST /fragmented #{kib}K", 512 * 1024 * 1024 // size) do
      HTTP::Request.new("POST", "/fragmented", body: IO::Sized.new(FragmentedBody.new(expected_body), size))
    end
  end
{% end %}

{% if flag?(:bench_wire) %}
  # Include HTTP parsing and fixed-length body framing on the same paths.
  # Rewind the connection buffer between requests, not the parsed request.
  simple = %({"value":"OK"})
  mixed = %({"value":"OK","count":3,"options":{"active":true}})
  {
    "wire GET /items"  => "GET /items/OK HTTP/1.1\r\nHost: localhost\r\n\r\n",
    "wire GET /search" => "GET /search?q=OK&limit=10 HTTP/1.1\r\nHost: localhost\r\n\r\n",
    "wire POST /json"  => "POST /json HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: #{simple.bytesize}\r\n\r\n#{simple}",
    "wire POST mixed"  => "POST /json HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: #{mixed.bytesize}\r\n\r\n#{mixed}",
  }.each do |label, wire|
    input = IO::Memory.new(wire)
    measure(handler, label) do
      input.rewind
      HTTP::Request.from_io(input).as(HTTP::Request)
    end
  end
{% end %}
