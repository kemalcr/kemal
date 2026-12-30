require "./spec_helper"

describe "Context" do
  context "headers" do
    it "sets content type" do
      get "/" do |env|
        env.response.content_type = "application/json"
        "Hello"
      end
      request = HTTP::Request.new("GET", "/")
      client_response = call_request_on_app(request)
      client_response.headers["Content-Type"].should eq("application/json")
    end

    it "parses headers" do
      get "/" do |env|
        name = env.request.headers["name"]
        "Hello #{name}"
      end
      headers = HTTP::Headers.new
      headers["name"] = "kemal"
      request = HTTP::Request.new("GET", "/", headers)
      client_response = call_request_on_app(request)
      client_response.body.should eq "Hello kemal"
    end

    it "sets response headers" do
      get "/" do |env|
        env.response.headers.add "Accept-Language", "tr"
      end
      request = HTTP::Request.new("GET", "/")
      client_response = call_request_on_app(request)
      client_response.headers["Accept-Language"].should eq "tr"
    end
  end

  context "storage" do
    it "distinguishes a missing key from a stored nil and isolates requests" do
      first = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
      second = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))

      first.get?("key").should be_nil
      expect_raises(KeyError) { first.get("key") }
      first.set("key", nil)
      first.get("key").should be_nil
      first.set("key", false)
      first.get?("key").should be_false
      second.get?("key").should be_nil
    end

    it "can store primitive types" do
      before_get "/" do |env|
        env.set "before_get", "Kemal"
        env.set "before_get_int", 123
        env.set "before_get_float", 3.5
      end

      get "/" do |env|
        {
          before_get:       env.get("before_get"),
          before_get_int:   env.get("before_get_int"),
          before_get_float: env.get("before_get_float"),
        }
      end

      request = HTTP::Request.new("GET", "/")
      io = IO::Memory.new
      response = HTTP::Server::Response.new(io)
      context = HTTP::Server::Context.new(request, response)
      Kemal::FilterHandler::INSTANCE.call(context)
      Kemal::RouteHandler::INSTANCE.call(context)

      context.get("before_get").should eq "Kemal"
      context.get("before_get_int").should eq 123
      context.get("before_get_float").should eq 3.5
    end

    it "can store custom types" do
      before_get "/" do |env|
        t = TestContextStorageType.new
        t.id = 32
        a = AnotherContextStorageType.new

        env.set "before_get_context_test", t
        env.set "another_context_test", a
      end

      get "/" do |env|
        {
          before_get_context_test: env.get("before_get_context_test"),
          another_context_test:    env.get("another_context_test"),
        }
      end

      request = HTTP::Request.new("GET", "/")
      io = IO::Memory.new
      response = HTTP::Server::Response.new(io)
      context = HTTP::Server::Context.new(request, response)
      Kemal::FilterHandler::INSTANCE.call(context)
      Kemal::RouteHandler::INSTANCE.call(context)

      context.get("before_get_context_test").as(TestContextStorageType).id.should eq 32
      context.get("another_context_test").as(AnotherContextStorageType).name.should eq "kemal-context"
    end

    it "fetches non-existent keys from store with get?" do
      get "/" { }

      request = HTTP::Request.new("GET", "/")
      io = IO::Memory.new
      response = HTTP::Server::Response.new(io)
      context = HTTP::Server::Context.new(request, response)
      Kemal::FilterHandler::INSTANCE.call(context)
      Kemal::RouteHandler::INSTANCE.call(context)

      context.get?("non_existent_key").should be_nil
      context.get?("another_non_existent_key").should be_nil
    end
  end

  it "uses the matching WebSocket params when an HTTP route shares the path" do
    get "/chat/:id" { "ok" }
    ws "/chat/:room" { |_, _| }
    request = HTTP::Request.new("GET", "/chat/hello%20world")
    context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))

    context.params.url.should eq({"room" => "hello world"})
    context.ws_route_found?.should be_true
    context.ws_route_lookup.params["room"].should eq("hello%20world")
  end

  context "route cache invalidation" do
    it "refreshes route lookup and url params after request method changes" do
      put "/items/:id" { "ok" }

      request = HTTP::Request.new(
        "POST",
        "/items/42",
        body: "_method=PUT",
        headers: HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-8"}
      )

      io = IO::Memory.new
      response = HTTP::Server::Response.new(io)
      context = HTTP::Server::Context.new(request, response)

      context.params.url.empty?.should be_true

      request.method = "PUT"
      context.invalidate_route_cache

      context.route_found?.should be_true
      context.params.url["id"].should eq "42"
    end
  end

  context "url params cache isolation" do
    it "does not mutate cached radix params across repeated requests" do
      get "/files/:path" do |env|
        env.params.url["path"]
      end

      path = "/%252e%252e%252fsecret.txt"
      first = call_request_on_app(HTTP::Request.new("GET", "/files#{path}"))
      second = call_request_on_app(HTTP::Request.new("GET", "/files#{path}"))

      first.body.should eq("%2e%2e%2fsecret.txt")
      second.body.should eq("%2e%2e%2fsecret.txt")
    end
  end
end
