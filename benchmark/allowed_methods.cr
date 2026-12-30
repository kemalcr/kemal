# Run with `crystal run --release benchmark/allowed_methods.cr`.
# Isolate the method probes on a route miss from exception handling and I/O.
require "../src/kemal"

def measure_methods(label : String, prefix : String, expected : Array(String))
  handler = Kemal::RouteHandler::INSTANCE
  paths = Array.new(8192) { |i| "#{prefix}/#{i}" }

  [10_000, 300_000].each do |count|
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do |i|
        methods = handler.allowed_methods(paths[i % paths.size])
        raise "unexpected methods: #{methods}" unless methods == expected
      end
    end
    bytes = GC.stats.total_bytes - allocated
    next if count == 10_000

    printf "%-20s %8.1f ns/probe %8.1f B/probe\n", label, elapsed.total_nanoseconds / count, bytes / count
  end
end

get "/items/:id" { "OK" }
post "/users/:id" { "OK" }
measure_methods("missing", "/none", [] of String)
measure_methods("POST", "/users", ["POST"])
measure_methods("GET with HEAD", "/items", %w[GET HEAD])

ws("/chat/:id", &.send("ok"))
measure_methods("WebSocket", "/chat", ["GET"])
measure_methods("missing with WS", "/none", [] of String)
