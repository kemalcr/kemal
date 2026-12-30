# Run with `crystal run --release benchmark/requests.cr`.
# Measure the handler chain without socket I/O or a load generator.
require "../src/kemal"

Kemal.config.logging = false
Kemal.config.serve_static = false
Kemal.config.env = "production"

get "/plain" { "OK" }
get "/items/:id" { |env| env.params.url["id"] }
get "/search" { |env| env.params.query["q"] }
post "/json" { |env| env.params.json["value"].as(String) }

Kemal.config.setup
handler = HTTP::Server.build_middleware(Kemal.config.handlers)

def measure(handler, path, &)
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  [10_000, 300_000].each do |count|
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do
        output.clear
        response.reset
        handler.call(HTTP::Server::Context.new(yield, response))
        response.close
        raise "unexpected response" unless response.status.ok? && output.to_slice[-2, 2] == "OK".to_slice
      end
    end
    bytes = GC.stats.total_bytes - allocated
    next if count == 10_000

    printf "%-20s %8.1f ns/req %8.1f B/req\n", path, elapsed.total_nanoseconds / count, bytes / count
  end
end

measure(handler, "GET /plain") { HTTP::Request.new("GET", "/plain") }
measure(handler, "GET /items/:id") { HTTP::Request.new("GET", "/items/OK") }
measure(handler, "GET /search") { HTTP::Request.new("GET", "/search?q=OK&limit=10") }
measure(handler, "POST /json") do
  HTTP::Request.new("POST", "/json", HTTP::Headers{"Content-Type" => "application/json; charset=utf-8"}, %({"value":"OK"}))
end
