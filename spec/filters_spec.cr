require "./spec_helper"

# Holds the response back until the rest of the chain is done, as kemal-cache does:
# `response.close` closes nothing yet.
class DeferredCloseHandler
  include HTTP::Handler

  private class Capture < IO::Memory
    def close : Nil
    end
  end

  def call(context)
    output = context.response.output
    capture = Capture.new
    context.response.output = capture
    begin
      call_next(context)
    ensure
      context.response.output = output
    end
    context.response.print capture.to_s
  end
end

describe "Kemal::FilterHandler" do
  it "preserves filter keys for built-in and custom methods" do
    (FILTER_METHODS.map(&.upcase) + %w[HEAD PROPFIND get]).each do |verb|
      Kemal::FilterHandler.filter_key(verb, :before).should eq("before/#{verb}")
      Kemal::FilterHandler.filter_key(verb, :after).should eq("after/#{verb}")
    end
  end

  it "handles with upcased 'POST'" do
    filter_handler = Kemal::FilterHandler.new
    filter_handler._add_route_filter("POST", "*", :before) do |env|
      env.set "sensitive", "1"
    end
    Kemal.config.add_filter_handler(filter_handler)

    post "/sensitive_post" do |env|
      env.get "sensitive"
    end

    request = HTTP::Request.new("POST", "/sensitive_post")
    client_response = call_request_on_app(request)
    client_response.status_code.should eq(200)
    client_response.body.should eq("1")
  end

  it "treats a downcased 'post' as unrouted" do
    filter_handler = Kemal::FilterHandler.new
    filter_handler._add_route_filter("POST", "*", :before) do |env|
      env.set "sensitive", "1"
    end
    Kemal.config.add_filter_handler(filter_handler)

    post "/sensitive_post" do
      "sensitive"
    end

    request = HTTP::Request.new("post", "/sensitive_post")
    client_response = call_request_on_app(request)
    # HTTP methods are case sensitive (RFC 9110 §9.1), so `post` matches no
    # route. The path is routed for `POST`, which makes this a 405 rather than
    # a 404.
    client_response.status_code.should eq(405)
    client_response.headers["Allow"].should eq("POST")
    client_response.body.should eq("Method Not Allowed")
  end

  context "HEAD requests served by the GET route" do
    it "runs before_get filters so HEAD cannot bypass them" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "/admin/*", :before) do |env|
        unless env.request.headers["Authorization"]? == "Bearer s3cret"
          halt env, status_code: 401, response: "Unauthorized"
        end
      end
      Kemal.config.add_filter_handler(filter_handler)

      handler_ran = false
      get "/admin/users" do
        handler_ran = true
        "users"
      end

      # No explicit HEAD route exists, so the GET handler serves this request.
      # The GET filters have to guard it just like they guard a plain GET.
      request = HTTP::Request.new("HEAD", "/admin/users")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(401)
      handler_ran.should be_false
    end

    it "runs after_get filters so HEAD is not missing from audit logs" do
      calls = [] of String

      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "/admin/*", :after) do |_env|
        calls << "after_get"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/admin/users" do
        calls << "handler"
        "users"
      end

      request = HTTP::Request.new("HEAD", "/admin/users")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      calls.should eq(["handler", "after_get"])
    end

    it "runs filters registered for the HEAD verb alongside the GET filters" do
      calls = [] of String

      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("HEAD", "/admin/*", :before) do |_env|
        calls << "before_head"
      end
      filter_handler._add_route_filter("GET", "/admin/*", :before) do |_env|
        calls << "before_get"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/admin/users" do
        calls << "handler"
        "users"
      end

      # Picking up the GET filters must not drop the ones registered for HEAD.
      request = HTTP::Request.new("HEAD", "/admin/users")
      call_request_on_app(request).status_code.should eq(200)
      calls.should eq(["before_head", "before_get", "handler"])
    end

    it "keeps the HEAD verb for an explicit HEAD route" do
      calls = [] of String

      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "/admin/*", :before) do |_env|
        calls << "before_get"
      end
      filter_handler._add_route_filter("HEAD", "/admin/*", :before) do |_env|
        calls << "before_head"
      end
      Kemal.config.add_filter_handler(filter_handler)

      Kemal::RouteHandler::INSTANCE.add_route("HEAD", "/admin/users") { "" }
      get "/admin/users" do
        "users"
      end

      request = HTTP::Request.new("HEAD", "/admin/users")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      calls.should eq(["before_head"])
    end

    it "still runs the GET filters for a plain GET request" do
      calls = [] of String

      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "/admin/*", :before) do |_env|
        calls << "before_get"
      end
      filter_handler._add_route_filter("GET", "/admin/*", :after) do |_env|
        calls << "after_get"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/admin/users" do
        calls << "handler"
        "users"
      end

      request = HTTP::Request.new("GET", "/admin/users")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      client_response.body.should eq("users")
      calls.should eq(["before_get", "handler", "after_get"])
    end
  end

  context "after filters" do
    it "does not crash when modifying headers for large responses (#759)" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "*", :after) do |env|
        env.response.content_type = "application/json"
      end
      Kemal.config.add_filter_handler(filter_handler)

      # Large enough to overflow the 8KB response output buffer: the headers
      # are flushed to the client before the after filter runs, so the header
      # change raises. The response must still be delivered intact instead of
      # crashing with an unhandled exception (#759).
      body = "a" * 100_000

      get "/big" do
        body
      end

      request = HTTP::Request.new("GET", "/big")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      client_response.body.should eq(body)
    end

    it "can modify response headers for small responses" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "*", :after) do |env|
        env.response.content_type = "application/json"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/small" do
        "ok"
      end

      request = HTTP::Request.new("GET", "/small")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      client_response.headers["Content-Type"].should eq("application/json")
      client_response.body.should eq("ok")
    end

    it "renders 500 when an after filter raises before the headers are sent" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "*", :after) do |_env|
        raise "after filter error"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/small" do
        "ok"
      end

      request = HTTP::Request.new("GET", "/small")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(500)
    end

    it "delivers the response as-is when an after filter raises after the headers were sent" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "*", :after) do |_env|
        raise "after filter error"
      end
      Kemal.config.add_filter_handler(filter_handler)

      body = "a" * 100_000

      get "/big" do
        body
      end

      request = HTTP::Request.new("GET", "/big")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      client_response.body.should eq(body)
    end

    it "does not crash when the route already streamed the response body" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "*", :after) do |env|
        env.response.content_type = "application/json"
      end
      Kemal.config.add_filter_handler(filter_handler)

      body = "b" * 100_000

      get "/stream" do |env|
        env.response.print(body)
        ""
      end

      request = HTTP::Request.new("GET", "/stream")
      client_response = call_request_on_app(request)
      client_response.status_code.should eq(200)
      client_response.body.should eq(body)
    end
  end

  it "runs before_all for an unmatched path whether or not an error handler is registered" do
    # `Kemal.run` registers an `error 404` outside the `test` environment and
    # nothing does inside it; `before_all` used to run only when one existed, so
    # an authentication guard ran in production and not under spec.
    Kemal.config.error_handlers.has_key?(404).should be_false

    filter_handler = Kemal::FilterHandler.new
    filter_handler._add_route_filter("ALL", "*", :before) do |env|
      env.response.headers["X-Seen"] = "1"
    end
    Kemal.config.add_filter_handler(filter_handler)

    response = call_request_on_app(HTTP::Request.new("GET", "/nope"))
    response.status_code.should eq(404)
    response.headers["X-Seen"].should eq("1")
  end

  it "lets before_all answer an unmatched path itself" do
    filter_handler = Kemal::FilterHandler.new
    filter_handler._add_route_filter("ALL", "*", :before) do |env|
      halt env, status_code: 401, response: "auth required"
    end
    Kemal.config.add_filter_handler(filter_handler)

    response = call_request_on_app(HTTP::Request.new("GET", "/nope"))
    response.status_code.should eq(401)
    response.body.should eq("auth required")
  end

  context "a WebSocket handshake" do
    it "runs before_get filters" do
      reached = false
      before_get "/chat" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      ws "/chat" { reached = true }

      request = HTTP::Request.new("GET", "/chat", ws_upgrade_headers_for_origin("http://localhost"))
      io = create_ws_request_and_return_io_and_context(build_main_handler, request)[0]
      io.to_s.should start_with("HTTP/1.1 401 Unauthorized")
      reached.should be_false
    end

    it "renders the error handler for a status a before filter set" do
      error 401 { "nope" }
      before_get("/chat", &.response.status_code=(401))
      ws "/chat" { }

      response = call_request_on_app(HTTP::Request.new("GET", "/chat", ws_upgrade_headers_for_origin("http://localhost")))
      response.status_code.should eq(401)
      response.body.should eq("nope")
    end

    it "leaves after filters out once the upgrade is on the wire" do
      ran = false
      after_get "/chat" { ran = true }
      ws "/chat" { }

      request = HTTP::Request.new("GET", "/chat", ws_upgrade_headers_for_origin("http://localhost"))
      io = create_ws_request_and_return_io_and_context(build_main_handler, request)[0]
      io.to_s.should contain("101 Switching Protocols")
      ran.should be_false
    end

    it "is told apart from a plain GET to the same path" do
      ran = false
      before_get "/chat" { ran = true }
      ws "/chat" { }

      call_request_on_app(HTTP::Request.new("GET", "/chat")).status_code.should eq(404)
      ran.should be_false
    end
  end

  # A method holding a `/` used to pick the route it resolved to while leaving
  # `request.path` pointing somewhere else, so a path-scoped filter never
  # recognized the request as one of its own (#820).
  context "a request method that is not an RFC 9110 token" do
    it "cannot step around a prefix-scoped before filter" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("ALL", "/admin/*", :before) do |env|
        halt env, status_code: 401, response: "auth required"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/admin/secret" do
        "TOP-SECRET-DATA"
      end

      call_request_on_app(HTTP::Request.new("GET", "/admin/secret")).status_code.should eq(401)

      response = call_request_on_app(crafted_method_request("GET/admin", "/secret"))
      response.status_code.should eq(400)
      response.body.should_not contain("TOP-SECRET-DATA")
    end

    it "cannot step around an exact-path before filter" do
      filter_handler = Kemal::FilterHandler.new
      filter_handler._add_route_filter("GET", "/account", :before) do |env|
        halt env, status_code: 401, response: "auth required"
      end
      Kemal.config.add_filter_handler(filter_handler)

      get "/account" do
        "ACCOUNT-DATA"
      end

      call_request_on_app(HTTP::Request.new("GET", "/account")).status_code.should eq(401)

      response = call_request_on_app(crafted_method_request("GET/account", "/"))
      response.status_code.should eq(400)
      response.body.should_not contain("ACCOUNT-DATA")
    end
  end

  # Path filters used to share one radix tree, which runs the single best
  # match for the request path: a more specific filter path hid a broader
  # guard on the same request. The specific filter is registered first below,
  # so it runs before the guard halts and both are seen to run.
  context "overlapping top-level path filters" do
    it "runs a glob guard next to a more specific static filter" do
      before_all "/api/public" do |env|
        env.response.headers["X-Public"] = "1"
      end
      before_all "/api/*" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      get "/api/public" { "PUBLIC" }
      get "/api/secret" { "SECRET" }

      response = call_request_on_app(HTTP::Request.new("GET", "/api/public"))
      response.status_code.should eq(401)
      response.headers["X-Public"].should eq("1")
      call_request_on_app(HTTP::Request.new("GET", "/api/secret")).status_code.should eq(401)
    end

    it "runs a param guard next to a static filter on one of its paths" do
      before_get "/users/me" do |env|
        env.response.headers["X-Me"] = "1"
      end
      before_get "/users/:id" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      get "/users/:id" { "USER" }

      response = call_request_on_app(HTTP::Request.new("GET", "/users/me"))
      response.status_code.should eq(401)
      response.headers["X-Me"].should eq("1")
    end

    it "runs both filters on paths that differ by a trailing slash" do
      before_all "/admin" do |env|
        env.response.headers["X-Admin"] = "1"
      end
      before_all "/admin/" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      get "/admin" { "ADMIN" }

      {"/admin", "/admin/"}.each do |path|
        response = call_request_on_app(HTTP::Request.new("GET", path))
        response.status_code.should eq(401)
        response.headers["X-Admin"].should eq("1")
      end
    end

    it "runs a glob guard next to a filter on its own prefix" do
      before_all "/admin/" do |env|
        env.response.headers["X-Admin"] = "1"
      end
      before_all "/admin/*" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      get "/admin" { "ADMIN" }

      response = call_request_on_app(HTTP::Request.new("GET", "/admin"))
      response.status_code.should eq(401)
      response.headers["X-Admin"].should eq("1")
    end

    it "matches each filter path exactly where radix does on its own" do
      filter_paths = ["/", "/admin", "/admin/", "/admin/*", "/users/:id", "/users/:id/posts", "/a//b", "/files/*path",
                      "/@:name", "/items:action", "/users/:id/", "/city/:name", "/v1/*rest/end"]
      request_paths = ["/", "/admin", "/admin/", "/admin/x", "/adminx", "/users", "/users/", "/users/5",
                       "/users/5/", "/users/5/posts", "/a//b", "/a/b", "/files", "/files/x/y",
                       "/filesx", "/files/", "/users//", "/users//posts", "/users/%2F", "/users/:id",
                       "/@", "/@kim", "/@kim/posts", "/items", "/items:purge", "/itemsets", "/items/a",
                       "/city/%ED%95%9C%EA%B8%80", "/city/", "/v1", "/v1/", "/v1/nested/path", "/v1x"]

      filter_paths.each do |filter_path|
        radix = Radix::Tree(Bool).new
        radix.add "/before/ALL/#{filter_path}", true
        ran = false
        handler = Kemal::FilterHandler.new
        handler._add_route_filter("ALL", filter_path, :before) { ran = true }

        request_paths.each do |request_path|
          ran = false
          handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", request_path), HTTP::Server::Response.new(IO::Memory.new)))
          {filter_path, request_path, ran}.should eq({filter_path, request_path, radix.find("/before/ALL/#{request_path}").found?})
        end
      end
    end

    it "keeps filter order when simple matches and Radix lookups overlap" do
      calls = [] of String
      before_get "/items/:id/parts/:part" { calls << "first" }
      before_get "/items/*" { calls << "glob" }
      before_get "/items/:id/parts/*rest" { calls << "last" }
      get "/items/:id/parts/:part" { |env| env.params.url["part"] }

      response = call_request_on_app(HTTP::Request.new("GET", "/items/42/parts/a%2Fb"))
      calls.should eq(%w[first glob last])
      response.body.should eq("a/b")
    end

    it "preserves full Radix keys when a custom verb contains a marker" do
      handler = Kemal::FilterHandler.new
      ran = false
      handler.before("X*READ", "/items/:id") { ran = true }
      Kemal::RouteHandler::INSTANCE.add_route("X*READ", "/other") { "ok" }
      request = HTTP::Request.new("X*READ", "/other")
      handler.call(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))

      tree = Radix::Tree(Bool).new
      tree.add "/before/X*READ//items/:id", true
      ran.should eq(tree.find("/before/X*READ//other").found?)
    end

    it "runs a filter path whose key the shared tree split" do
      calls = [] of String
      before_get "/users/:id" { calls << "user" }
      before_get "/users/:uid/posts" { calls << "posts" }
      get "/users/:id" { "USER" }
      get "/users/:id/posts" { "POSTS" }

      call_request_on_app(HTTP::Request.new("GET", "/users/5"))
      call_request_on_app(HTTP::Request.new("GET", "/users/5/posts"))
      calls.should eq(["user", "posts"])
    end

    it "takes filter paths the shared tree refused" do
      calls = [] of String
      before_get "/users/me" { calls << "me" }
      before_get "/users/:id" { calls << "user" }
      before_get "/users/:uid/posts" { calls << "posts" }
      get "/users/:id/posts" { "POSTS" }

      call_request_on_app(HTTP::Request.new("GET", "/users/5/posts")).status_code.should eq(200)
      calls.should eq(["posts"])
    end

    it "runs a block registered for several matching paths once" do
      calls = 0
      before_all ["/admin", "/admin/*"] { calls += 1 }
      before_all ["/admin", "/admin"] { calls += 10 }
      get "/admin" { "ADMIN" }
      get "/admin/users" { "USERS" }

      call_request_on_app(HTTP::Request.new("GET", "/admin"))
      calls.should eq(11)
      call_request_on_app(HTTP::Request.new("GET", "/admin/users"))
      calls.should eq(12)
    end

    it "runs no before filter after one that halts, in any step" do
      calls = [] of String
      before_all "/api/*" do |env|
        calls << "guard"
        halt env, status_code: 401, response: "auth required"
      end
      before_all "/api/*" { calls << "same path" }
      before_all "/api/public" { |env| calls << "all"; env.response.content_type = "application/json" }
      before_get "*" { calls << "global get" }
      before_get "/api/public" { |env| calls << "get"; env.response.content_type = "application/json" }
      after_get "/api/public" { calls << "after get" }
      after_all { calls << "after all" }

      router = Kemal::Router.new
      router.before { calls << "router" }
      router.get "/public" { calls << "handler"; "PUBLIC" }
      mount "/api", router

      response = call_request_on_app(HTTP::Request.new("GET", "/api/public"))
      response.status_code.should eq(401)
      response.body.should eq("auth required")
      calls.should eq(["guard", "after get", "after all"])
    end

    # An output that middleware wrapped may not say when the response under it is
    # closed (the stdlib's compression) or may put closing it off (kemal-cache), so
    # a refused request still ran its route.
    {Kemal::CompressHandler, HTTP::CompressHandler, DeferredCloseHandler}.each do |output_handler|
      it "keeps a refused request from its route under #{output_handler}" do
        calls = [] of String
        use output_handler.new
        before_all "/halt" { |env| halt env, status_code: 401, response: "auth required" }
        before_all "/redirect", &.redirect("/login")
        before_all "/*" { calls << "global" }
        before_all "/halt" { calls << "later filter" }
        router = Kemal::Router.new
        router.before { |env| halt env, status_code: 401, response: "auth required" }
        router.get "/x" { calls << "handler"; "SECRET" }
        router.post "/x" { calls << "handler"; "SECRET" }
        router.sse "/events" { calls << "handler" }
        mount "/router", router
        {"/halt", "/redirect"}.each do |path|
          get(path) { calls << "handler"; "SECRET" }
          post(path) { calls << "handler"; "SECRET" }
        end

        {"/halt" => 401, "/redirect" => 302, "/router/x" => 401}.each do |path, status|
          %w[GET HEAD POST].each do |method|
            %w[identity gzip deflate].each do |coding|
              calls.clear
              response = call_request_on_app(HTTP::Request.new(method, path, HTTP::Headers{"Accept-Encoding" => coding}))
              {path, method, coding, response.status_code, calls}.should eq({path, method, coding, status, ["global"]})
              response.body.should_not contain("SECRET")
            end
          end
        end
        calls.clear
        call_request_on_app(HTTP::Request.new("GET", "/router/events")).status_code.should eq(401)
        calls.should eq(["global"])
      end

      it "keeps a refused handshake from its WebSocket route under #{output_handler}" do
        opened = false
        use output_handler.new
        before_all { |env| halt env, status_code: 401, response: "auth required" }
        ws("/ws") { opened = true }

        response = call_request_on_app(HTTP::Request.new("GET", "/ws", ws_upgrade_headers_for_origin))
        response.status_code.should eq(401)
        opened.should be_false
      end

      it "renders the error page of a refused request under #{output_handler}" do
        ran = false
        use output_handler.new
        error(401) { "error page" }
        before_all { |env| halt env.status(401) }
        get("/") { ran = true; "SECRET" }

        response = call_request_on_app(HTTP::Request.new("GET", "/"))
        response.status_code.should eq(401)
        response.body.should_not contain("SECRET")
        ran.should be_false
      end
    end

    it "runs no path filter after a global filter that halts" do
      ran = false
      before_all { |env| halt env, status_code: 401, response: "auth required" }
      before_all "/api/public" { ran = true }
      get "/api/public" { "PUBLIC" }

      call_request_on_app(HTTP::Request.new("GET", "/api/public")).status_code.should eq(401)
      ran.should be_false
    end

    it "runs every matching after filter" do
      calls = [] of String
      after_get "/reports/*" { calls << "glob" }
      after_get "/reports/:id" { calls << "param" }
      after_get "/reports/daily" { calls << "static" }
      get "/reports/:id" { calls << "handler"; "REPORT" }

      call_request_on_app(HTTP::Request.new("GET", "/reports/daily"))
      calls.should eq(["handler", "glob", "param", "static"])
    end

    it "runs every matching GET filter for a HEAD served by the GET route" do
      before_get "/admin/users" do |env|
        env.response.headers["X-Users"] = "1"
      end
      before_get "/admin/*" do |env|
        halt env, status_code: 401, response: "auth required"
      end
      handler_ran = false
      get "/admin/users" { handler_ran = true; "users" }

      response = call_request_on_app(HTTP::Request.new("HEAD", "/admin/users"))
      response.status_code.should eq(401)
      response.headers["X-Users"].should eq("1")
      handler_ran.should be_false
    end

    it "runs every matching before_all filter for an unrouted request" do
      before_all "/api/nope" do |env|
        env.response.headers["X-Nope"] = "1"
      end
      before_all "/api/*" do |env|
        halt env, status_code: 401, response: "auth required"
      end

      response = call_request_on_app(HTTP::Request.new("GET", "/api/nope"))
      response.status_code.should eq(401)
      response.headers["X-Nope"].should eq("1")
    end

    it "runs global filters first, then path filters in the order their paths were registered" do
      calls = [] of String
      before_get "/orders/me" { calls << "static 1" }
      before_get "/orders/*" { calls << "glob" }
      before_get "*" { calls << "global" }
      before_get "/orders/:id" { calls << "param" }
      before_get "/orders/me" { calls << "static 2" }
      before_get "/orders/other" { calls << "unmatched" }
      get "/orders/:id" { calls << "handler"; "ORDER" }

      call_request_on_app(HTTP::Request.new("GET", "/orders/me"))
      calls.should eq(["global", "static 1", "static 2", "glob", "param", "handler"])
    end
  end
end
