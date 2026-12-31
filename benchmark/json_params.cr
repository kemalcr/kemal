# Run with crystal run --release benchmark/json_params.cr.
require "../src/kemal"

# A non-string at the end of an object used to discard all preceding
# strings and allocate them again when falling back to JSON.parse.
def measure_json_params(label, body)
  headers = HTTP::Headers{"Content-Type" => "application/json"}
  expected = JSON.parse(body).as_h.transform_values(&.raw)
  request = HTTP::Request.new("POST", "/", headers, body)
  raise "wrong params" unless Kemal::ParamParser.new(request).json == expected
  [1_000, 25_000].each do |count|
    GC.collect
    allocated = GC.stats.total_bytes
    elapsed = Time.measure do
      count.times do
        request = HTTP::Request.new("POST", "/", headers, body)
        params = Kemal::ParamParser.new(request).json
        raise "wrong field count" unless params.size == expected.size
      end
    end
    bytes = GC.stats.total_bytes - allocated
    next if count == 1_000
    printf "%-24s %8.1f ns/req %8.1f B/req\n", label, elapsed.total_nanoseconds / count, bytes / count
  end
end

[1, 8, 30, 33].each do |size|
  fields = size.times.join(",") { |i| %("field#{i}":"value#{i}") }
  measure_json_params("#{size} strings", %({#{fields}}))
  measure_json_params("#{size} strings, bool first", %({"flag":true,#{fields}}))
  measure_json_params("#{size} strings, bool near end", %({#{fields},"flag":true,"after":"last"}))
  measure_json_params("#{size} strings, bool last", %({#{fields},"flag":true}))
end
