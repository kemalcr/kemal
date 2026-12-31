# Run with `crystal run --release benchmark/json_response.cr`.
require "../src/kemal"

def measure_json(label, data, &)
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), response)
  expected = data.to_json
  iterations = Math.min(100_000, 64 * 1024 * 1024 // expected.bytesize)
  [iterations // 10, iterations].each do |count|
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do
        output.clear
        response.reset
        yield context, data
        response.close
      end
    end
    bytes = GC.stats.total_bytes - allocated
    output.rewind
    actual = HTTP::Client::Response.from_io(output)
    raise "invalid response" unless actual.body == expected && actual.headers["Content-Type"] == "application/json"
    next unless count == iterations
    printf "%-16s %8d bytes %10.1f ns/req %10.1f B/req\n", label, expected.bytesize, elapsed.total_nanoseconds / count, bytes / count
  end
end

[1, 128, 2048].each do |size|
  rows = Array.new(size) { |i| {id: i, title: "A row of JSON data", enabled: true} }
  measure_json("env.json", rows) { |env, data| env.json(data) }
  measure_json("to_json(io)", rows) do |env, data|
    env.response.content_type = "application/json"
    data.to_json(env.response)
  end
end
