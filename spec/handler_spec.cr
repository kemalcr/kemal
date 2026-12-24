require "./spec_helper"

class OnlyHandler < Kemal::Handler
  only ["/only"]

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class ExcludeHandler < Kemal::Handler
  exclude ["/exclude"]

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Exclude"
    call_next env
  end
end

class PostOnlyHandler < Kemal::Handler
  only ["/only", "/route1", "/route2"], "POST"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class PostExcludeHandler < Kemal::Handler
  exclude ["/exclude"], "POST"

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Exclude"
    call_next env
  end
end

class ExcludeHandlerPercentW < Kemal::Handler
  exclude %w[/exclude]

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Exclude"
    call_next env
  end
end

class PostOnlyHandlerPercentW < Kemal::Handler
  only %w[/only /route1 /route2], "POST"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class AllMethodsOnlyHandler < Kemal::Handler
  only ["/only"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class ExactAllMethodsOnlyHandler < Kemal::Handler
  only ["/admin"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class ExactAllMethodsExcludeHandler < Kemal::Handler
  exclude ["/public"], "*"

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Secure"
    call_next env
  end
end

class HeadOnlyHandler < Kemal::Handler
  only ["/head-only"], "HEAD"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class HeadExcludeHandler < Kemal::Handler
  exclude ["/head-exclude"], "HEAD"

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Exclude"
    call_next env
  end
end

class PrefixOnlyHandler < Kemal::Handler
  only ["/admin/*"]

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class PrefixAllMethodsOnlyHandler < Kemal::Handler
  only ["/admin/*"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Only"
    call_next env
  end
end

class PrefixAllMethodsExcludeHandler < Kemal::Handler
  exclude ["/public/*"], "*"

  def call(env)
    return call_next(env) if exclude_match?(env)
    env.response.print "Secure"
    call_next env
  end
end

class AdminPrefixHandler < Kemal::Handler
  only ["/admin/*"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Admin"
    call_next env
  end
end

class ApiPrefixHandler < Kemal::Handler
  only ["/api/*"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print "Api"
    call_next env
  end
end

# Answers with the name of its class instead of the route, for the requests its
# `only` and `exclude` rules leave to it.
abstract class ScopedGuard < Kemal::Handler
  def call(env)
    return call_next(env) if exclude_match?(env) || !only_match?(env)
    env.response.print self.class.name
  end
end

class ParentGuard < ScopedGuard
  only ["/admin"], "*"
  only ["/api/*"], "POST"
  exclude ["/api/login"], "*"
end

class ChildGuard < ParentGuard
end

class GrandchildGuard < ChildGuard
end

class OwnOnlyGuard < ParentGuard
  only ["/own", "/api/*"], "*"
end

class OwnOnlyChildGuard < OwnOnlyGuard
end

class OwnExcludeGuard < ParentGuard
  exclude ["/admin"], "*"
end

class NoExcludeGuard < ParentGuard
  exclude [] of String
end

private class PrivateGuard < ParentGuard
end

class GenericGuard(T) < ScopedGuard
  only ["/admin", "/api/*"], "*"
end

class GenericChildGuard(T) < GenericGuard(T)
end

class SplatGuard(*T) < ScopedGuard
  only ["/admin", "/api/*"], "*"
end

# Generic handlers without any rules, which answer every request.
class GenericHandler(T) < Kemal::Handler
  def initialize(@value : T)
  end

  def call(env)
    env.response.print "generic #{@value}"
  end
end

class TypedGenericHandler(T) < Kemal::Handler
  def initialize(@value : T)
  end

  def call(context : HTTP::Server::Context)
    context.response.print "typed generic #{@value}"
  end
end

# Rules can also be declared in a method, for the paths an app passes in. They add
# up per type, so every example takes another one for *role*.
class ConfiguredGuard(T) < Kemal::Handler
  def initialize(@role : T, paths : Array(String), method : String = "*")
    only paths, method
  end

  def self.protect(paths : Array(String))
    only paths, "*"
  end

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print self.class.name
  end
end

module GuardRules
  include Kemal::HandlerInterface

  only ["/admin"], "*"

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print self.class.name
  end
end

class ModuleGuard
  include GuardRules
end

class ModuleOwnGuard
  include GuardRules
  only ["/own"], "*"
end

class ModuleOwnChildGuard < ModuleOwnGuard
end

class ConfiguredChildGuard < ConfiguredGuard(Float64)
  def initialize
    @role = 1.0
  end
end

# A mixin without rules, which gives a class the interface once more.
module MixedIn
  include Kemal::HandlerInterface
end

class MixedInFirstGuard
  include MixedIn
  include GuardRules
end

class MixedInLastGuard
  include GuardRules
  include MixedIn

  def call(env)
    return call_next(env) unless only_match?(env)
    env.response.print self.class.name
  end
end

class MixedInChildGuard < ParentGuard
  include MixedIn

  def call(env)
    return call_next(env) if exclude_match?(env) || !only_match?(env)
    env.response.print self.class.name
  end
end

# `only` may run more than once, in a block and conditionally.
class RepeatedGuard < ScopedGuard
  %w[GET POST].each { |method| only ["/admin"], method }
  only ["/own"] if HTTP_METHODS.includes?("get")
end

class RepeatedChildGuard < RepeatedGuard
end

# Named like its namespace, private in it, and reading a constant of the app.
module NamedGuard
  class NamedGuard < ParentGuard
  end

  private class NestedPrivateGuard < NamedGuard
  end

  def self.nested : HTTP::Handler
    NestedPrivateGuard.new
  end
end

module Rules
  PATHS = ["/own"]
end

class ConstantGuard < ScopedGuard
  only Rules::PATHS
end

private def guarded(handler : HTTP::Handler) : Array(String)
  use handler
  {% for method in %w[get post] %}
    {{ method.id }}("/*path") { "open" }
  {% end %}

  {"GET /admin", "POST /admin", "GET /api/x", "POST /api/x", "POST /api/login", "GET /own", "GET /other"}.select do |line|
    method, path = line.split(' ')
    call_request_on_app(HTTP::Request.new(method, path)).body == handler.class.name
  end.to_a
end

describe "Handler" do
  it "adds custom handler before before_*" do
    filter_middleware = Kemal::FilterHandler.new
    filter_middleware._add_route_filter("GET", "/", :before) do |env|
      env.response << " is"
    end

    filter_middleware._add_route_filter("GET", "/", :before) do |env|
      env.response << " so"
    end
    use CustomTestHandler.new

    get "/" do
      " Great"
    end
    request = HTTP::Request.new("GET", "/")
    client_response = call_request_on_app(request)
    client_response.status_code.should eq(200)
    client_response.body.should eq("Kemal is so Great")
  end

  it "runs specified only_routes in middleware" do
    get "/only" do
      "Get"
    end
    use OnlyHandler.new
    request = HTTP::Request.new("GET", "/only")
    client_response = call_request_on_app(request)
    client_response.body.should eq "OnlyGet"
  end

  it "doesn't run specified exclude_routes in middleware" do
    get "/" do
      "Get"
    end
    get "/exclude" do
      "Exclude"
    end
    use ExcludeHandler.new
    request = HTTP::Request.new("GET", "/")
    client_response = call_request_on_app(request)
    client_response.body.should eq "ExcludeGet"
  end

  it "runs specified only_routes with method in middleware" do
    post "/only" do
      "Post"
    end
    get "/only" do
      "Get"
    end
    use PostOnlyHandler.new
    request = HTTP::Request.new("POST", "/only")
    client_response = call_request_on_app(request)
    client_response.body.should eq "OnlyPost"
  end

  it "doesn't run specified exclude_routes with method in middleware" do
    post "/exclude" do
      "Post"
    end
    post "/only" do
      "Post"
    end
    use PostOnlyHandler.new
    use PostExcludeHandler.new
    request = HTTP::Request.new("POST", "/only")
    client_response = call_request_on_app(request)
    client_response.body.should eq "OnlyExcludePost"
  end

  it "adds a handler at given position" do
    post_handler = PostOnlyHandler.new
    use post_handler, position: 1
    Kemal.config.setup
    Kemal.config.handlers[1].should eq post_handler
  end

  it "assigns custom handlers" do
    post_only_handler = PostOnlyHandler.new
    post_exclude_handler = PostExcludeHandler.new
    Kemal.config.handlers = [post_only_handler, post_exclude_handler]
    Kemal.config.handlers.should eq [post_only_handler, post_exclude_handler]
  end

  it "is able to use %w in macros" do
    post_only_handler = PostOnlyHandlerPercentW.new
    exclude_handler = ExcludeHandlerPercentW.new
    Kemal.config.handlers = [post_only_handler, exclude_handler]
    Kemal.config.handlers.should eq [post_only_handler, exclude_handler]
  end

  it "runs only_routes for all methods when method is *" do
    post "/only" do
      "Post"
    end
    delete "/only" do
      "Delete"
    end
    use AllMethodsOnlyHandler.new

    post_response = call_request_on_app(HTTP::Request.new("POST", "/only"))
    post_response.body.should eq "OnlyPost"

    delete_response = call_request_on_app(HTTP::Request.new("DELETE", "/only"))
    delete_response.body.should eq "OnlyDelete"
  end

  it "keeps exact only_routes with method * path-scoped" do
    get "/admin" do
      "Admin"
    end
    post "/admin" do
      "Admin"
    end
    get "/admin/users" do
      "Users"
    end
    get "/other" do
      "Other"
    end
    use ExactAllMethodsOnlyHandler.new

    call_request_on_app(HTTP::Request.new("GET", "/admin")).body.should eq "OnlyAdmin"
    call_request_on_app(HTTP::Request.new("POST", "/admin")).body.should eq "OnlyAdmin"
    call_request_on_app(HTTP::Request.new("GET", "/admin/users")).body.should eq "Users"
    call_request_on_app(HTTP::Request.new("GET", "/other")).body.should eq "Other"
  end

  it "keeps exact exclude_routes with method * path-scoped" do
    get "/public" do
      "Public"
    end
    get "/public/logo.png" do
      "Asset"
    end
    post "/secret" do
      "Secret"
    end
    use ExactAllMethodsExcludeHandler.new

    call_request_on_app(HTTP::Request.new("GET", "/public")).body.should eq "Public"
    call_request_on_app(HTTP::Request.new("GET", "/public/logo.png")).body.should eq "SecureAsset"
    call_request_on_app(HTTP::Request.new("POST", "/secret")).body.should eq "SecureSecret"
  end

  it "runs only_routes for path prefixes ending with /*" do
    get "/admin" do
      "Root"
    end
    get "/admin/users" do
      "Users"
    end
    get "/adminx" do
      "Other"
    end
    use PrefixOnlyHandler.new

    call_request_on_app(HTTP::Request.new("GET", "/admin")).body.should eq "OnlyRoot"
    call_request_on_app(HTTP::Request.new("GET", "/admin/users")).body.should eq "OnlyUsers"
    call_request_on_app(HTTP::Request.new("GET", "/adminx")).body.should eq "Other"
  end

  it "runs only_routes for path prefixes on all methods" do
    post "/admin/users" do
      "Users"
    end
    use PrefixAllMethodsOnlyHandler.new

    response = call_request_on_app(HTTP::Request.new("POST", "/admin/users"))
    response.body.should eq "OnlyUsers"
  end

  it "skips exclude_routes for path prefixes on all methods" do
    get "/public/logo.png" do
      "Asset"
    end
    post "/secret" do
      "Secret"
    end
    use PrefixAllMethodsExcludeHandler.new

    call_request_on_app(HTTP::Request.new("GET", "/public/logo.png")).body.should eq "Asset"
    call_request_on_app(HTTP::Request.new("POST", "/secret")).body.should eq "SecureSecret"
  end

  it "runs a GET-scoped only handler for a HEAD request served by the GET route" do
    get "/admin/users" do
      "Users"
    end
    use PrefixOnlyHandler.new

    # HEAD has no route of its own, so the GET handler runs and the GET-scoped
    # middleware has to run with it. The body is suppressed, so the byte count
    # is what shows whether the handler prefixed its output.
    get_response = call_request_on_app(HTTP::Request.new("GET", "/admin/users"))
    get_response.body.should eq "OnlyUsers"

    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/admin/users"))
    head_response.body.should eq ""
    head_response.headers["Content-Length"].should eq("9")
  end

  it "keeps only_routes scoped to HEAD matching a HEAD request" do
    get "/head-only" do
      "abc"
    end
    use HeadOnlyHandler.new

    # Following the GET route must not drop the request method: a rule the app
    # deliberately scoped to HEAD has to keep matching.
    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/head-only"))
    head_response.headers["Content-Length"].should eq("7")
  end

  it "keeps exclude_routes scoped to HEAD excluding a HEAD request" do
    get "/head-exclude" do
      "abcdef"
    end
    use HeadExcludeHandler.new

    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/head-exclude"))
    head_response.headers["Content-Length"].should eq("6")
  end

  it "keeps a POST-scoped only handler off HEAD requests" do
    get "/route1" do
      "Get"
    end
    use PostOnlyHandler.new

    # POST carries its own handler, so a POST rule still has nothing to say
    # about a HEAD request that runs the GET handler.
    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/route1"))
    head_response.headers["Content-Length"].should eq("3")
  end

  it "keeps the HEAD verb for an explicit HEAD route" do
    Kemal::RouteHandler::INSTANCE.add_route("HEAD", "/admin/users") { "explicit" }
    get "/admin/users" do
      "Users"
    end
    use PrefixOnlyHandler.new

    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/admin/users"))
    head_response.headers["Content-Length"].should eq("8")
  end

  it "applies a GET-scoped exclude to HEAD requests served by the GET route" do
    get "/exclude" do
      "Exclude"
    end
    use ExcludeHandler.new

    get_response = call_request_on_app(HTTP::Request.new("GET", "/exclude"))
    get_response.body.should eq "Exclude"

    head_response = call_request_on_app(HTTP::Request.new("HEAD", "/exclude"))
    head_response.headers["Content-Length"].should eq("7")
  end

  it "scopes path prefixes to the handler class" do
    get "/admin/users" do
      "Users"
    end
    get "/api/users" do
      "Users"
    end
    use AdminPrefixHandler.new
    use ApiPrefixHandler.new

    call_request_on_app(HTTP::Request.new("GET", "/admin/users")).body.should eq "AdminUsers"
    call_request_on_app(HTTP::Request.new("GET", "/api/users")).body.should eq "ApiUsers"
  end

  # `only` and `exclude` keep one set of rules per class. A subclass used to start
  # from none, so a guard it inherited silently stood aside for every request.
  describe "rules of a subclass" do
    it "leaves the parent to go by its own rules" do
      guarded(ParentGuard.new).should eq(["GET /admin", "POST /admin", "POST /api/x"])
    end

    {ChildGuard, GrandchildGuard, PrivateGuard}.each do |guard|
      it "guards the paths of the parent with #{guard}" do
        guarded(guard.new).should eq(["GET /admin", "POST /admin", "POST /api/x"])
      end
    end

    it "guards the paths of the parent whatever the subclass is called" do
      guarded(NamedGuard::NamedGuard.new).should eq(["GET /admin", "POST /admin", "POST /api/x"])
    end

    it "guards the paths of the parent with a private class in a namespace" do
      guarded(NamedGuard.nested).should eq(["GET /admin", "POST /admin", "POST /api/x"])
    end

    {OwnOnlyGuard, OwnOnlyChildGuard}.each do |guard|
      it "replaces the only rules of the parent and keeps its exclude rules with #{guard}" do
        guarded(guard.new).should eq(["GET /api/x", "POST /api/x", "GET /own"])
      end
    end

    it "replaces the exclude rules of the parent and keeps its only rules" do
      guarded(OwnExcludeGuard.new).should eq(["POST /api/x", "POST /api/login"])
    end

    it "drops the exclude rules of the parent for an empty list" do
      guarded(NoExcludeGuard.new).should eq(["GET /admin", "POST /admin", "POST /api/x", "POST /api/login"])
    end

    it "keeps them when the subclass mixes in a module with the interface" do
      guarded(MixedInChildGuard.new).should eq(["GET /admin", "POST /admin", "POST /api/x"])
    end

    it "leaves the rules of the parent as they are when a subclass adds its own" do
      guarded(OwnOnlyGuard.new)
      Kemal.config.clear
      Kemal::RouteHandler::INSTANCE.routes = Radix::Tree(Kemal::Route).new
      guarded(ParentGuard.new).should eq(["GET /admin", "POST /admin", "POST /api/x"])
    end
  end

  {GenericGuard(Int32), GenericChildGuard(String), SplatGuard(Int32, String)}.each do |guard|
    it "applies the rules of a generic handler with #{guard}" do
      guarded(guard.new).should eq(["GET /admin", "POST /admin", "GET /api/x", "POST /api/x", "POST /api/login"])
    end
  end

  it "runs a generic handler" do
    use GenericHandler.new(:one)
    get("/") { "open" }
    call_request_on_app(HTTP::Request.new("GET", "/")).body.should eq("generic one")
  end

  it "runs a generic handler that restricts the context" do
    use TypedGenericHandler.new(:one)
    get("/") { "open" }
    call_request_on_app(HTTP::Request.new("GET", "/")).body.should eq("typed generic one")
  end

  it "applies the rules a generic handler declares in a method" do
    guarded(ConfiguredGuard.new(:admin, ["/admin", "/api/*"])).should eq(["GET /admin", "POST /admin", "GET /api/x", "POST /api/x", "POST /api/login"])
  end

  it "matches the rules a generic handler declares in a method" do
    handler = ConfiguredGuard.new('a', ["/admin", "/api/*"])

    matched = %w[/admin /api/x /other].select do |path|
      handler.only_match?(HTTP::Server::Context.new(HTTP::Request.new("GET", path), HTTP::Server::Response.new(IO::Memory.new)))
    end
    matched.should eq(%w[/admin /api/x])
  end

  it "applies the rules a generic handler declares in a class method to a subclass" do
    ConfiguredGuard(Float64).protect(["/admin"])
    guarded(ConfiguredChildGuard.new).should eq(["GET /admin", "POST /admin"])
  end

  it "takes the method of a rule in any case" do
    guarded(ConfiguredGuard.new("admin", ["/admin", "/api/*"], "post")).should eq(["POST /admin", "POST /api/x", "POST /api/login"])
  end

  it "matches a param and a glob in the path of a prefix rule" do
    handler = ConfiguredGuard.new(1, ["/users/:id/*", "/users/:name/posts/*"])
    use handler
    get("/*path") { "open" }

    guarded = %w[/users /users/1 /users/1/edit /users/1/posts/2 /other].select do |path|
      call_request_on_app(HTTP::Request.new("GET", path)).body == handler.class.name
    end
    guarded.should eq(%w[/users/1 /users/1/edit /users/1/posts/2])
  end

  it "raises for a rule that does not start with a slash" do
    {"admin", "admin/*", ""}.each do |path|
      expect_raises(Kemal::Exceptions::InvalidPathStartException, %(only "#{path}")) do
        ConfiguredGuard.new(true, [path])
      end
    end
  end

  it "leaves the constants of the app visible in a handler" do
    guarded(ConstantGuard.new).should eq(["GET /own"])
  end

  {ModuleGuard, MixedInFirstGuard, MixedInLastGuard}.each do |guard|
    it "applies the rules of a module that includes HandlerInterface with #{guard}" do
      guarded(guard.new).should eq(["GET /admin", "POST /admin"])
    end
  end

  {ModuleOwnGuard, ModuleOwnChildGuard}.each do |guard|
    it "prefers a class's own rules over its module's with #{guard}" do
      guarded(guard.new).should eq(["GET /own"])
    end
  end

  {RepeatedGuard, RepeatedChildGuard}.each do |guard|
    it "adds up the rules of repeated declarations with #{guard}" do
      guarded(guard.new).should eq(["GET /admin", "POST /admin", "GET /own"])
    end
  end
end
