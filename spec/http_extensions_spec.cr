require "./spec_helper"

describe "Kemal HTTP extensions" do
  it "uses the same path as HTTP::Request for each request target" do
    ["/", "/foo", "/%2F/abc", "//example/path", "/x?y=z", "/x#fragment", "*", "http://example.org/x", "/" + "x" * 300].each do |target|
      request = HTTP::Request.new("GET", target)
      request.kemal_path.should eq(request.path)
    end
  end

  it "respects path and query changes before and after routing" do
    request = HTTP::Request.new("GET", "/first")
    request.kemal_path.should eq("/first")
    request.path = "/second"
    request.query = "a=b"
    request.kemal_path.should eq("/second")
    request.path = "/third"
    request.kemal_path.should eq("/third")
    request.query.should eq("a=b")
  end

  it "writes the same bytes for custom statuses, repeated fields and reused responses" do
    io = IO::Memory.new
    response = HTTP::Server::Response.new(io)
    results = [false, true, false].map do |optimized|
      io.clear
      response.reset
      response.kemal_headers! if optimized
      response.status_code = 201
      response.status_message = "Saved"
      response.content_type = "text/plain"
      response.headers.add("Set-Cookie", "first=a")
      response.headers.add("X-Trace", "one")
      response.headers.add("Set-Cookie", "second=b")
      response.headers.add("x-trace", "two")
      response.print("body")
      response.close
      response.headers_sent?.should be_true
      io.to_s
    end
    results.uniq.size.should eq(1)
    results.first.should contain("201 Saved\r\n")
    results.first.should contain("Set-Cookie: first=a\r\nSet-Cookie: second=b\r\n")
  end
end
