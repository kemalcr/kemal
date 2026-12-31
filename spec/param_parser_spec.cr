require "./spec_helper"

private class PartialPeekBody < IO::Memory
  def peek : Bytes
    bytes = super
    bytes.empty? ? bytes : bytes[0, 1]
  end
end

def multipart_request(body : String, boundary = "AaB03x")
  headers = HTTP::Headers{
    "Content-Type"      => "multipart/form-data; boundary=#{boundary}",
    "Transfer-Encoding" => "chunked",
  }

  HTTP::Request.new("POST", "/", headers, IO::Memory.new(body))
end

def json_request(content_type : String)
  HTTP::Request.new("POST", "/", body: %({"id": 7}), headers: HTTP::Headers{"Content-Type" => content_type})
end

# A multipart body of one one-byte file part per name, in order.
def multipart_files_body(names : Enumerable(String), boundary = "AaB03x")
  String.build do |body|
    names.each_with_index do |name, i|
      body << "--" << boundary << "\r\n"
      body << %(Content-Disposition: form-data; name="#{name}"; filename="f#{i}.txt"\r\n\r\n)
      body << "x\r\n"
    end
    body << "--" << boundary << "--\r\n"
  end
end

describe "ParamParser" do
  it "keeps empty URL params local and preserves caller-supplied hash defaults" do
    request = HTTP::Request.new("GET", "/")
    parser = Kemal::ParamParser.new(request)
    parser.url["id"] = "local"
    parser.url["id"].should eq("local")
    Kemal::ParamParser.new(request).url.should be_empty
    defaults = Hash(String, String).new { "fallback" }
    Kemal::ParamParser.new(request, defaults).url["id"].should eq("fallback")
    parser.update_url_params({"id" => "a%2520b"})
    parser.url["id"].should eq("a%20b")
    parser.update_url_params({} of String => String)
    parser.url.should be_empty
  end

  it "preserves standard query and form parsing including empty repeated values" do
    ["", "a", "&&", "=&&a&b=&=v", "a=&a=2&a&b=x=y", "a=b;z=1", "a=b+c", "%20=x&b=%2F", "a=%zz"].each do |source|
      expected = HTTP::Params.parse(source)
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-8"}
      parser = Kemal::ParamParser.new(HTTP::Request.new("POST", "/?#{source}", headers, source))
      parser.query.should eq(expected)
      parser.body.should eq(expected)
    end
  end

  it "matches JSON.parse for flat, escaped, mixed and nested objects" do
    [
      %({}), %({"":""}), %({"k":"v","k":"later"}), " \t{ \"a\" \n: \"x\", \"b\": \"y\" }\r\n",
      %({"a":"x","b":true,"c":null,"d":1.5}), %({"a":"x","b":[1,2],"c":{"d":42}}),
      %({"k":"한글"}), %({"a":"\\u0061","b":"\\""}), %({"x":"#{"a" * 4096}"}),
    ].each do |source|
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, source)
      parser = Kemal::ParamParser.new(request)
      parser.json.should eq(JSON.parse(source).as_h.transform_values(&.raw))
      parser.raw_body.should eq(source)
    end
  end

  it "preserves values and field order across the offset buffer boundary and on late fallback" do
    headers = HTTP::Headers{"Content-Type" => "application/json"}
    [1, 30, 32, 33, 80].each do |count|
      fields = count.times.join(",") { |i| %("key#{i}":"value#{i}") }
      [%({#{fields}}), %({"flag":true,#{fields}}), %({#{fields},"flag":true}),
       %({#{fields}, "key0":"changed", "tail":""}), %({#{fields},"flag":true,"after":"last"}), %({#{fields},"flag":false }), %({#{fields},"key0":null}), %({#{fields},"tail":"한글"}), %({#{fields},"tail":"a\\nb"})].each do |source|
        request = HTTP::Request.new("POST", "/", headers, source)
        params = Kemal::ParamParser.new(request).json
        params.to_a.should eq(JSON.parse(source).as_h.transform_values(&.raw).to_a)
      end
    end
  end

  it "rejects malformed string maps even after reading a valid prefix" do
    [%({"a":"b",}), %({"k":"v"}{}), %({"a":"b" "c":"d"}), %({"a":"b\nc"}), %({"a":"b","c":}), %({"a":"x")].each do |source|
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, source)
      expect_raises(Kemal::Exceptions::BadRequest) { Kemal::ParamParser.new(request).json }
    end
  end

  it "retains edits to each parameter collection across repeated reads" do
    parser = Kemal::ParamParser.new(json_request("application/json"), {"id" => "%2520"})

    parser.url["id"].should eq("%20")
    parser.query["q"] = "changed"
    parser.body["field"] = "added"
    parser.json["id"] = 42_i64

    parser.url["id"].should eq("%20")
    parser.query["q"].should eq("changed")
    parser.body["field"].should eq("added")
    parser.json["id"].should eq(42)
    parser.raw_body.should eq(%({"id": 7}))
  end

  it "parses query params" do
    Route.new "POST", "/" do |env|
      hasan = env.params.query["hasan"]
      "Hello #{hasan}"
    end
    request = HTTP::Request.new("POST", "/?hasan=cemal")
    query_params = Kemal::ParamParser.new(request).query
    query_params["hasan"].should eq "cemal"
  end

  it "parses multiple values for query params" do
    Route.new "POST", "/" do |env|
      hasan = env.params.query["hasan"]
      "Hello #{hasan}"
    end
    request = HTTP::Request.new("POST", "/?hasan=cemal&hasan=lamec")
    query_params = Kemal::ParamParser.new(request).query
    query_params.fetch_all("hasan").should eq ["cemal", "lamec"]
  end

  it "parses url params" do
    kemal = Kemal::RouteHandler::INSTANCE
    kemal.add_route "POST", "/hello/:hasan" do |env|
      "hello #{env.params.url["hasan"]}"
    end
    request = HTTP::Request.new("POST", "/hello/cemal")
    # Radix tree MUST be run to parse url params.
    context = create_request_and_return_io_and_context(kemal, request)[1]
    url_params = Kemal::ParamParser.new(request, context.route_lookup.params).url
    url_params["hasan"].should eq "cemal"
  end

  it "decodes url params" do
    kemal = Kemal::RouteHandler::INSTANCE
    kemal.add_route "POST", "/hello/:email/:money/:spanish" do |env|
      email = env.params.url["email"]
      money = env.params.url["money"]
      spanish = env.params.url["spanish"]
      "Hello, #{email}. You have #{money}. The spanish word of the day is #{spanish}."
    end
    request = HTTP::Request.new("POST", "/hello/sam%2Bspec%40gmail.com/%2419.99/a%C3%B1o")
    # Radix tree MUST be run to parse url params.
    context = create_request_and_return_io_and_context(kemal, request)[1]
    url_params = Kemal::ParamParser.new(request, context.route_lookup.params).url
    url_params["email"].should eq "sam+spec@gmail.com"
    url_params["money"].should eq "$19.99"
    url_params["spanish"].should eq "año"
  end

  it "passes a malformed percent-escape in a url param through unchanged" do
    kemal = Kemal::RouteHandler::INSTANCE
    kemal.add_route "GET", "/tag/:name" { "" }
    request = HTTP::Request.new("GET", "/tag/100%25%zz%C3")
    context = create_request_and_return_io_and_context(kemal, request)[1]
    url_params = Kemal::ParamParser.new(request, context.route_lookup.params).url
    # `%25` decodes; `%zz` is not an escape and stays; `%C3` alone is a lone
    # UTF-8 lead byte, decoded as-is.
    url_params["name"].should eq "100%%zz\xC3"
  end

  it "parses url-encoded body of a QUERY request" do
    request = HTTP::Request.new(
      "QUERY",
      "/",
      body: "q=kemal",
      headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
    )
    body_params = Kemal::ParamParser.new(request).body
    body_params["q"].should eq "kemal"
  end

  it "parses JSON body of a QUERY request" do
    request = HTTP::Request.new(
      "QUERY",
      "/",
      body: %({"q": "kemal"}),
      headers: HTTP::Headers{"Content-Type" => "application/json"},
    )
    json_params = Kemal::ParamParser.new(request).json
    json_params["q"].should eq "kemal"
  end

  it "parses request body" do
    Route.new "POST", "/" do |env|
      name = env.params.query["name"]
      age = env.params.query["age"]
      hasan = env.params.body["hasan"]
      "Hello #{name} #{hasan} #{age}"
    end

    request = HTTP::Request.new(
      "POST",
      "/?hasan=cemal",
      body: "name=serdar&age=99",
      headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
    )

    query_params = Kemal::ParamParser.new(request).query
    {"hasan" => "cemal"}.each do |k, v|
      query_params[k].should eq(v)
    end

    body_params = Kemal::ParamParser.new(request).body
    {"name" => "serdar", "age" => "99"}.each do |k, v|
      body_params[k].should eq(v)
    end
  end

  it "parses multiple values in request body" do
    Route.new "POST", "/" do |env|
      hasan = env.params.body["hasan"]
      "Hello #{hasan}"
    end

    request = HTTP::Request.new(
      "POST",
      "/",
      body: "hasan=cemal&hasan=lamec",
      headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
    )

    body_params = Kemal::ParamParser.new(request).body
    body_params.fetch_all("hasan").should eq(["cemal", "lamec"])
  end

  context "when content type is application/json" do
    it "parses request body" do
      Route.new "POST", "/" { }

      request = HTTP::Request.new(
        "POST",
        "/",
        body: "{\"name\": \"Serdar\"}",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      json_params = Kemal::ParamParser.new(request).json
      json_params.should eq({"name" => "Serdar"})
    end

    it "parses request body when passed charset" do
      Route.new "POST", "/" { }

      request = HTTP::Request.new(
        "POST",
        "/",
        body: "{\"name\": \"Serdar\"}",
        headers: HTTP::Headers{"Content-Type" => "application/json; charset=utf-8"},
      )

      json_params = Kemal::ParamParser.new(request).json
      json_params.should eq({"name" => "Serdar"})
    end

    it "parses request body for array" do
      Route.new "POST", "/" { }

      request = HTTP::Request.new(
        "POST",
        "/",
        body: "[1]",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      json_params = Kemal::ParamParser.new(request).json
      json_params.should eq({"_json" => [1]})
    end

    it "parses request body and query params" do
      Route.new "POST", "/" { }

      request = HTTP::Request.new(
        "POST",
        "/?foo=bar",
        body: "[1]",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      query_params = Kemal::ParamParser.new(request).query
      {"foo" => "bar"}.each do |k, v|
        query_params[k].should eq(v)
      end

      json_params = Kemal::ParamParser.new(request).json
      json_params.should eq({"_json" => [1]})
    end

    it "handles no request body" do
      Route.new "GET", "/" { }

      request = HTTP::Request.new(
        "GET",
        "/",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      url_params = Kemal::ParamParser.new(request).url
      url_params.should eq({} of String => String)

      query_params = Kemal::ParamParser.new(request).query
      query_params.to_s.should eq("")

      body_params = Kemal::ParamParser.new(request).body
      body_params.to_s.should eq("")

      json_params = Kemal::ParamParser.new(request).json
      json_params.should eq({} of String => String | Int64 | Float64 | Bool | Hash(String, JSON::Any) | Array(JSON::Any)?)
    end
  end

  context "when content type is incorrect" do
    it "does not parse request body" do
      Route.new "POST", "/" do |env|
        name = env.params.body["name"]
        age = env.params.body["age"]
        hasan = env.params.query["hasan"]
        "Hello #{name} #{hasan} #{age}"
      end

      request = HTTP::Request.new(
        "POST",
        "/?hasan=cemal",
        body: "name=serdar&age=99",
        headers: HTTP::Headers{"Content-Type" => "text/plain"},
      )

      query_params = Kemal::ParamParser.new(request).query
      query_params["hasan"].should eq("cemal")

      body_params = Kemal::ParamParser.new(request).body
      body_params.to_s.should eq("")
    end
  end

  describe "raw_body" do
    it "copies a buffered body and leaves the next request untouched" do
      bytes = "abcdefnext".to_slice.dup
      input = IO::Memory.new(bytes)
      body = IO::Sized.new(input, 6)
      Kemal.config.max_request_body_size = 6
      parser = Kemal::ParamParser.new(HTTP::Request.new("POST", "/", body: body))

      parser.raw_body.should eq("abcdef")
      body.read_remaining.should eq(0)
      input.gets_to_end.should eq("next")
      bytes.fill(0_u8)
      parser.raw_body.should eq("abcdef")
    end

    it "reads the whole fixed-length body when only a prefix is buffered" do
      input = PartialPeekBody.new("abcdefnext")
      body = IO::Sized.new(input, 6)
      parser = Kemal::ParamParser.new(HTTP::Request.new("POST", "/", body: body))

      parser.raw_body.should eq("abcdef")
      input.gets_to_end.should eq("next")
    end

    it "accepts the maximum Int32 limit for buffered and partially buffered bodies" do
      Kemal.config.max_request_body_size = Int32::MAX
      [IO::Memory.new("abcdefnext"), PartialPeekBody.new("abcdefnext")].each do |input|
        body = IO::Sized.new(input, 6)
        parser = Kemal::ParamParser.new(HTTP::Request.new("POST", "/", body: body))

        parser.raw_body.should eq("abcdef")
        input.gets_to_end.should eq("next")
      end
    end

    it "applies the body limit even when all bytes are buffered" do
      Kemal.config.max_request_body_size = 5
      body = IO::Sized.new(IO::Memory.new("abcdef"), 6)
      parser = Kemal::ParamParser.new(HTTP::Request.new("POST", "/", body: body))

      expect_raises(Kemal::Exceptions::PayloadTooLarge) { parser.raw_body }
    end

    it "returns raw body for url-encoded form" do
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "name=serdar&age=99",
        headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
      )

      parser = Kemal::ParamParser.new(request)
      parser.raw_body.should eq("name=serdar&age=99")
      parser.body["name"].should eq("serdar")
      parser.body["age"].should eq("99")
    end

    it "returns raw body for JSON" do
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "{\"name\": \"Serdar\"}",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      parser = Kemal::ParamParser.new(request)
      parser.raw_body.should eq("{\"name\": \"Serdar\"}")
      parser.json["name"].should eq("Serdar")
    end

    it "caches body so it can be accessed multiple times" do
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "foo=bar&baz=qux",
        headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
      )

      parser = Kemal::ParamParser.new(request)
      parser.raw_body.should eq("foo=bar&baz=qux")
      parser.raw_body.should eq("foo=bar&baz=qux")
      parser.body["foo"].should eq("bar")
      parser.raw_body.should eq("foo=bar&baz=qux")
    end

    it "returns the body whatever its content type" do
      # It used to come back empty for anything but a form or JSON body, so a
      # `text/plain` or XML request looked like it had none.
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "some body",
        headers: HTTP::Headers{"Content-Type" => "text/plain"},
      )

      Kemal::ParamParser.new(request).raw_body.should eq("some body")
    end

    it "returns the body when content-type is missing" do
      request = HTTP::Request.new("POST", "/", body: "some body")

      Kemal::ParamParser.new(request).raw_body.should eq("some body")
    end

    it "applies the body limit to any content type" do
      Kemal.config.max_request_body_size = 4
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "some body",
        headers: HTTP::Headers{"Content-Type" => "text/plain"},
      )

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).raw_body
      end
    end

    it "does not read a multipart body, which parse_files streams" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="field"\r
        \r
        hello\r
        --#{boundary}--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body, boundary))

      parser.raw_body.should eq("")
      parser.body["field"].should eq("hello")
    end
  end

  context "JSON media types" do
    it "keeps the buffered body available after parsing JSON" do
      data = %({"name":"Kemal","nested":{"key":3}})
      body = IO::Sized.new(IO::Memory.new(data), data.bytesize)
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
      parser = Kemal::ParamParser.new(request)
      parser.json["nested"].as(Hash(String, JSON::Any))["key"].as_i.should eq(3)
      parser.raw_body.should eq(data)
    end

    it "parses a structured-syntax +json type" do
      # RFC 6839: `application/vnd.api+json`, `application/ld+json`, ... are JSON.
      Kemal::ParamParser.new(json_request("application/vnd.api+json")).json["id"].should eq(7)
      Kemal::ParamParser.new(json_request("application/ld+json; charset=utf-8")).json["id"].should eq(7)
    end

    it "matches the media type case-insensitively" do
      Kemal::ParamParser.new(json_request("Application/JSON")).json["id"].should eq(7)
    end

    it "does not take a type that merely starts with application/json for JSON" do
      Kemal::ParamParser.new(json_request("application/jsonp")).json.should be_empty
    end
  end

  context "Payload too large" do
    it "raises PayloadTooLarge when body exceeds limit" do
      Kemal.config.max_request_body_size = 10
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "12345678901",
        headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
      )

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).body
      end
    end

    it "raises PayloadTooLarge when Content-Length exceeds limit" do
      Kemal.config.max_request_body_size = 10
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "1",
        headers: HTTP::Headers{
          "Content-Type" => "application/x-www-form-urlencoded",
        },
      )
      request.headers["Content-Length"] = "11"

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).body
      end
    end

    it "parses body when size is within limit" do
      Kemal.config.max_request_body_size = 20
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "name=serdar",
        headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
      )

      body_params = Kemal::ParamParser.new(request).body
      body_params["name"].should eq("serdar")
    end

    it "raises PayloadTooLarge for JSON body exceeding limit" do
      Kemal.config.max_request_body_size = 10
      request = HTTP::Request.new(
        "POST",
        "/",
        body: "{\"foo\":\"bar\"}",
        headers: HTTP::Headers{"Content-Type" => "application/json"},
      )

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).json
      end
    end

    it "raises PayloadTooLarge for chunked multipart form fields" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="field"\r
        \r
        abcdefghijk\r
        --#{boundary}--\r
        MULTIPART

      Kemal.config.max_request_body_size = body.bytesize - 1
      request = multipart_request(body, boundary)

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).body
      end
    end

    it "raises PayloadTooLarge for chunked multipart file uploads" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="file"; filename="huge.txt"\r
        Content-Type: text/plain\r
        \r
        abcdefghijk\r
        --#{boundary}--\r
        MULTIPART

      Kemal.config.max_request_body_size = body.bytesize - 1
      request = multipart_request(body, boundary)

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).files
      end
    end

    it "raises PayloadTooLarge when multipart form field exceeds its own limit" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="field"\r
        \r
        abcdefghijk\r
        --#{boundary}--\r
        MULTIPART

      Kemal.config.max_request_body_size = body.bytesize + 100
      Kemal.config.max_multipart_form_field_size = 5
      request = multipart_request(body, boundary)

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).body
      end
    end

    it "parses multipart form field within its own limit" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="field"\r
        \r
        hello\r
        --#{boundary}--\r
        MULTIPART

      Kemal.config.max_request_body_size = body.bytesize + 100
      Kemal.config.max_multipart_form_field_size = 10
      request = multipart_request(body, boundary)

      Kemal::ParamParser.new(request).body["field"].should eq("hello")
    end
  end

  context "file part limit" do
    # These drive the parser directly, without the handler chain that would
    # unwind its temporary files, so each spec cleans up after the parser itself.
    it "raises PayloadTooLarge when a request carries more file parts than max_file_uploads" do
      Kemal.config.max_file_uploads = 2
      parser = Kemal::ParamParser.new(multipart_request(multipart_files_body(%w[a b c])))

      expect_raises(Kemal::Exceptions::PayloadTooLarge, "Too many file parts (max 2)") do
        parser.files
      end
    ensure
      parser.try &.cleanup_temporary_files
    end

    it "accepts exactly max_file_uploads file parts" do
      Kemal.config.max_file_uploads = 2
      parser = Kemal::ParamParser.new(multipart_request(multipart_files_body(%w[a b])))

      parser.files.keys.should eq(%w[a b])
    ensure
      parser.try &.cleanup_temporary_files
    end

    it "counts array file parts against the limit" do
      Kemal.config.max_file_uploads = 2
      parser = Kemal::ParamParser.new(multipart_request(multipart_files_body(%w[a[] a[] a[]])))

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        parser.files
      end
    ensure
      parser.try &.cleanup_temporary_files
    end

    it "does not count form fields without a filename" do
      Kemal.config.max_file_uploads = 1
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="one"\r
        \r
        1\r
        --#{boundary}\r
        Content-Disposition: form-data; name="two"\r
        \r
        2\r
        --#{boundary}\r
        Content-Disposition: form-data; name="file"; filename="f.txt"\r
        \r
        x\r
        --#{boundary}--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body, boundary))
      parser.files.keys.should eq(["file"])
      parser.body["two"].should eq("2")
    ensure
      parser.try &.cleanup_temporary_files
    end

    it "refuses every file part when max_file_uploads is 0" do
      Kemal.config.max_file_uploads = 0
      request = multipart_request(multipart_files_body(%w[a]))

      expect_raises(Kemal::Exceptions::PayloadTooLarge) do
        Kemal::ParamParser.new(request).files
      end
    end

    it "raises BadRequest for any part header the stdlib cannot parse" do
      cd = "Content-Disposition: form-data; "
      [
        cd + %(name=),
        cd + %(name="a\\"),
        cd + %(name="a"; size=abc),
        cd + %(name="a"; read-date="Mon, 01 Jan 12345 00:00:00 GMT"),
        cd + %(name="a"; creation-date="Mon, 01 Jan 2016 00:00:00 -9999"),
        "X-Custom: \u0001\r\n#{cd}name=\"a\"",
      ].each do |part_headers|
        request = multipart_request("--AaB03x\r\n#{part_headers}\r\n\r\nx\r\n--AaB03x--\r\n")

        expect_raises(Kemal::Exceptions::BadRequest) do
          Kemal::ParamParser.new(request).body
        end
      end
    end

    it "raises BadRequest when a part over a limit ends a truncated body" do
      cd = "Content-Disposition: form-data; "
      Kemal.config.max_multipart_form_field_size = 10
      expect_raises(Kemal::Exceptions::BadRequest) do
        Kemal::ParamParser.new(multipart_request("--AaB03x\r\n#{cd}name=\"a\"\r\n\r\n#{"x" * 20}")).body
      end

      Kemal.config.max_file_uploads = 0
      expect_raises(Kemal::Exceptions::BadRequest) do
        Kemal::ParamParser.new(multipart_request("--AaB03x\r\n#{cd}name=\"f\"; filename=\"f\"\r\n\r\nx")).files
      end
    end

    it "lets an error raised by Kemal while reading a part propagate" do
      Kemal.config.max_multipart_form_field_size = -2
      request = multipart_request("--AaB03x\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nx\r\n--AaB03x--\r\n")

      expect_raises(ArgumentError) do
        Kemal::ParamParser.new(request).body
      end
    end
  end

  context "all_files" do
    it "shares one multipart parse between grouped uploads, single uploads and fields" do
      body = <<-MULTIPART
        --AaB03x\r
        Content-Disposition: form-data; name="docs[]"; filename="f0.txt"\r
        \r
        first\r
        --AaB03x\r
        Content-Disposition: form-data; name="title"\r
        \r
        example\r
        --AaB03x\r
        Content-Disposition: form-data; name="photo"; filename="f1.txt"\r
        \r
        photo\r
        --AaB03x\r
        Content-Disposition: form-data; name="docs[]"; filename="f2.txt"\r
        \r
        last\r
        --AaB03x--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body))

      docs = parser.all_files["docs[]"]
      docs.map(&.filename).should eq(%w[f0.txt f2.txt])
      photo = parser.files["photo"]
      photo.filename.should eq("f1.txt")
      parser.body["title"].should eq("example")
      parser.all_files["docs[]"].should be(docs)
      parser.cleanup_temporary_files
      (docs + [photo]).each { |upload| File.exists?(upload.path).should be_false }
    ensure
      parser.try &.cleanup_temporary_files
    end

    it "parses the body on first access" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="files[]"; filename="a.txt"\r
        \r
        a\r
        --#{boundary}\r
        Content-Disposition: form-data; name="files[]"; filename="b.txt"\r
        \r
        b\r
        --#{boundary}--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body, boundary))

      parser.all_files["files[]"].map(&.filename).should eq(["a.txt", "b.txt"])
    ensure
      parser.try &.cleanup_temporary_files
    end
  end

  context "FileUpload" do
    it "reads the spooled upload through path and open" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="file"; filename="upload.txt"\r
        \r
        kemal is fast\r
        --#{boundary}--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body, boundary))

      upload = parser.files["file"]
      File.read(upload.path).should eq("kemal is fast")
      upload.open(&.gets_to_end).should eq("kemal is fast")
      # Reading twice starts from the top both times: `open` hands out a fresh handle.
      upload.open(&.gets_to_end).should eq("kemal is fast")
    ensure
      parser.try &.cleanup_temporary_files
    end

    {% if flag?(:linux) %}
      it "holds no file descriptor for a spooled upload" do
        # Counted through /proc/self/fd. A descriptor per upload is what the
        # default ulimit runs out of a few concurrent requests in.
        parser = Kemal::ParamParser.new(multipart_request(multipart_files_body(%w[a b c])))
        before = Dir.children("/proc/self/fd").size

        parser.files.size.should eq(3)

        (Dir.children("/proc/self/fd").size - before).should eq(0)
      ensure
        parser.try &.cleanup_temporary_files
      end
    {% end %}

    it "still serves the deprecated tempfile as an open handle at the start" do
      parser = Kemal::ParamParser.new(multipart_request(multipart_files_body(%w[a])))
      upload = parser.files["a"]

      handle = upload.tempfile
      handle.gets_to_end.should eq("x")
      # The same handle again, as before; `cleanup` closes it.
      upload.tempfile.should be(handle)
      parser.cleanup_temporary_files
      handle.closed?.should be_true
      File.exists?(upload.path).should be_false
    end

    it "reports the size it wrote, not the size the part claimed" do
      boundary = "AaB03x"
      body = <<-MULTIPART
        --#{boundary}\r
        Content-Disposition: form-data; name="file"; filename="upload.txt"; size=999\r
        \r
        kemal is fast\r
        --#{boundary}--\r
        MULTIPART
      parser = Kemal::ParamParser.new(multipart_request(body, boundary))

      parser.files["file"].size.should eq(13)
    ensure
      parser.try &.cleanup_temporary_files
    end
  end
end
