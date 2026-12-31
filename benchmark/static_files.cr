# Run from the repository with `crystal run --release benchmark/static_files.cr`.
require "../src/kemal"

handler = Kemal::StaticFileHandler.new("#{__DIR__}/../spec/static")
handler.next = ->(env : HTTP::Server::Context) { env.response.print "next" }
path = "/dir/test.txt"
data = File.read("#{__DIR__}/../spec/static#{path}")
output = IO::Memory.new
response = HTTP::Server::Response.new(output)
handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", path), response))
response.close
etag = response.headers["ETag"]

[
  {"miss", "/items/42", HTTP::Headers.new, 200, "next"},
  {"file", path, HTTP::Headers.new, 200, data},
  {"cached", path, HTTP::Headers{"If-None-Match" => etag}, 304, ""},
  {"range", path, HTTP::Headers{"Range" => "bytes=0-1"}, 206, data.byte_slice(0, 2)},
].each do |label, target, headers, status, body|
  [1_000, 20_000].each do |count|
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do
        output.clear
        response.reset
        handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", target, headers), response))
        response.close
        raise "wrong response" unless response.status_code == status && output.to_slice[output.size - body.bytesize, body.bytesize] == body.to_slice
      end
    end
    bytes = GC.stats.total_bytes - allocated
    next if count == 1_000
    printf "%-8s %8.1f ns/req %8.1f B/req\n", label, elapsed.total_nanoseconds / count, bytes / count
  end
end
