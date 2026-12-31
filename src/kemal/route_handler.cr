require "radix"

module Kemal
  # Small, private LRU cache used by the router to avoid full cache clears
  # when many distinct paths are accessed. Keeps get/put at O(1).
  # This is intentionally minimal and file-local to avoid API surface.
  class LRUCache(K, V)
    # Doubly-linked list node
    class Node(K, V)
      property key : K
      property value : V
      property prev : Node(K, V)?
      property next : Node(K, V)?

      def initialize(@key : K, @value : V)
        @prev = nil
        @next = nil
      end
    end

    getter capacity : Int32
    @map : Hash(K, Node(K, V))
    @head : Node(K, V)? # most-recent
    @tail : Node(K, V)? # least-recent

    def initialize(@capacity : Int32)
      @map = Hash(K, Node(K, V)).new
      @head = nil
      @tail = nil
    end

    def size : Int32
      @map.size
    end

    def get(key : K) : V?
      if node = @map[key]?
        move_to_front(node)
        return node.value
      end
      nil
    end

    def put(key : K, value : V) : Nil
      return if @capacity <= 0

      if node = @map[key]?
        node.value = value
        move_to_front(node)
        return
      end

      # A full cache can reuse the detached tail for the incoming entry.
      if @map.size >= @capacity && (node = @tail)
        delete(node.key)
        node.key = key
        node.value = value
      else
        node = Node(K, V).new(key, value)
      end
      @map[key] = node
      insert_front(node)
    end

    def delete(key : K) : Nil
      node = @map.delete(key)
      return unless node

      prev = node.prev
      nxt = node.next

      if prev
        prev.next = nxt
      else
        @head = nxt
      end

      if nxt
        nxt.prev = prev
      else
        @tail = prev
      end
    end

    def delete_if(& : K, V -> Bool) : Nil
      node = @head
      while current = node
        node = current.next
        delete(current.key) if yield current.key, current.value
      end
    end

    private def insert_front(node : Node(K, V))
      node.prev = nil
      node.next = @head
      @head.try(&.prev=(node))
      @head = node
      @tail = node if @tail.nil?
    end

    private def move_to_front(node : Node(K, V))
      return if node == @head

      # unlink
      prev = node.prev
      nxt = node.next
      prev.try(&.next=(nxt))
      nxt.try(&.prev=(prev))

      # fix tail if needed
      if node == @tail
        @tail = prev
      end

      insert_front(node)
    end
  end

  class RouteHandler
    include HTTP::Handler

    INSTANCE = new

    getter routes

    getter cached_routes

    @revision = 0_u64
    @simple_routes = true

    # Setter is synchronized for thread-safety when specs reset the cache.
    def cached_routes=(cache : LRUCache(String, Radix::Result(Route)))
      @cache_mutex.synchronize { reset_cache(cache) }
    end

    # :nodoc:
    def resize_cache(capacity : Int32) : Nil
      @cache_mutex.synchronize do
        return if @cached_routes.capacity == capacity
        reset_cache(LRUCache(String, Radix::Result(Route)).new(capacity))
      end
    end

    private def reset_cache(cache)
      @revision &+= 1
      @cached_routes = cache
      @admissions = ADMISSION_BURST
      @recent_misses = Set(UInt64).new
    end

    # Rebuilds the verb index `allowed_methods` probes with, so a tree handed
    # over wholesale advertises the routes it already carries instead of none.
    def routes=(routes : Radix::Tree(Route))
      methods = collect_methods(routes.root)
      @cache_mutex.synchronize do
        @registered_methods = methods
        rebuild_probe_methods
        @routes = routes
        @simple_routes = routes.root.placeholder?
        reset_cache(LRUCache(String, Radix::Result(Route)).new(@cached_routes.capacity))
      end
    end

    def initialize
      @routes = Radix::Tree(Route).new
      @registered_methods = Set(String).new
      @cached_routes = LRUCache(String, Radix::Result(Route)).new(Kemal.config.max_route_cache_size)
      @cache_mutex = Mutex.new
    end

    # Keep registration order for route_on_path, but probe in Allow order.
    # A standalone HEAD comes last. GET supplies its own implicit HEAD.
    private ALLOW_ORDER = HTTP_METHODS.map(&.upcase) + ["HEAD"]
    @probe_methods = [] of String

    private def rebuild_probe_methods
      @probe_methods = ALLOW_ORDER.select { |method| @registered_methods.includes?(method) }
    end

    private def collect_methods(node : Radix::Node(Route), methods = Set(String).new) : Set(String)
      if payload = node.payload?
        methods << payload.method
      end
      node.children.each { |child| collect_methods(child, methods) }
      methods
    end

    def call(context : HTTP::Server::Context)
      process_request(context)
    end

    # Adds a given route to routing tree.
    def add_route(method : String, path : String, filters : FilterHandler::ScopedFilters? = nil, &handler : HTTP::Server::Context -> _)
      key = radix_path(method, path)
      route = Route.new(method, path, filters, &handler)
      @cache_mutex.synchronize do
        @routes.add key, route
        @revision &+= 1
        rebuild_probe_methods if @registered_methods.add?(method)
        # Distinct literal paths cannot displace one another unless a route
        # ends in a slash or a HEAD registration replaces a GET fallback.
        @simple_routes &&= !path.ends_with?('/') && !key.includes?(':') && !key.includes?('*')
        if @cached_routes.size > 0 && (!@simple_routes || method == "HEAD")
          invalidate_matches(method)
        end
      end
    end

    # Adding a route can split existing Radix nodes, changing even an empty
    # glob or trailing-slash match on a different path. Keep exact literals
    # and other verbs, but discard ambiguous results for the affected verb.
    private def invalidate_matches(method : String)
      @cached_routes.delete_if do |key, result|
        route = result.payload
        # Implicit HEAD entries carry the GET payload.
        next true if method == "HEAD" && route.method == "GET" && key.starts_with?("/HEAD/")
        # Splitting the root also changes captures for a verbatim pattern.
        next true if key.includes?(':') || key.includes?('*')
        route.method == method && (!result.params.empty? || key.ends_with?('/') || route.path.ends_with?('/'))
      end
    end

    # Give a cold cache room for a burst of requests. Each reused parameterized
    # path earns one more first-use insertion. A stream of unique IDs eventually
    # stores only hashes, leaving the LRU and frequently used routes intact.
    private ADMISSION_BURST = 64
    @admissions = ADMISSION_BURST
    @recent_misses = Set(UInt64).new

    # Called under @cache_mutex. The hash only decides whether to insert the
    # freshly resolved result. A hit always requires the complete method/path.
    private def admit_route?(key : String, route : Radix::Result(Route)) : Bool
      return true if route.params.empty? || @cached_routes.capacity <= ADMISSION_BURST

      if @admissions > 0
        @admissions -= 1
        return true
      end

      hash = key.hash
      if @recent_misses.includes?(hash)
        @admissions = 1
        return true
      end

      @recent_misses.clear if @recent_misses.size >= @cached_routes.capacity
      @recent_misses << hash
      false
    end

    # Look up a route in the LRU or resolve it through Radix.
    # Cache access is synchronized so multiple fibers can call this concurrently.
    #
    # A method and path that cannot both be believed - see `Utils.routable?` - resolve
    # to no route at all rather than to the one their run-together key happens to name.
    def lookup_route(verb : String, path : String)
      return Radix::Result(Route).new unless Utils.routable?(verb, path)

      lookup_path = radix_path(verb, path)

      routes, revision = @cache_mutex.synchronize do
        if cached_route = @cached_routes.get(lookup_path)
          @admissions += 1 if @admissions < ADMISSION_BURST && !cached_route.params.empty?
          return cached_route
        end
        {@routes, @revision}
      end

      route = routes.find(lookup_path)

      if verb == "HEAD" && !route.found?
        # On HEAD requests, implicitly fallback to running the GET handler.
        # Keep the original HEAD key for the cache.
        route = routes.find(radix_path("GET", path))
      end

      if route.found?
        @cache_mutex.synchronize do
          # An earlier lookup must not repopulate an invalidated cache.
          if revision == @revision && admit_route?(lookup_path, route)
            @cached_routes.put(lookup_path, route)
          end
        end
      end
      route
    end

    # Returns every HTTP method registered for *path*, in `Allow` header order,
    # or an empty array when nothing is routed there.
    #
    # The radix tree is keyed by `/METHOD/path`, so there is no way to ask it
    # which methods a path carries - each routable verb has to be looked up in
    # turn. `HEAD` is reported wherever `GET` is, matching the `HEAD` -> `GET`
    # fallback in `lookup_route`.
    #
    # Deliberately bypasses the route cache: this only runs for a request that
    # already failed to match, and priming the LRU with one entry per verb would
    # let mismatched requests evict the routes actually being served.
    #
    # Only verbs the application actually registered are probed, so an app
    # serving `GET` and `POST` pays two tree lookups here rather than one per
    # routable verb - this is the path scanner traffic takes. The index is
    # maintained by `add_route` and rebuilt from the tree by `routes=`, which
    # are the two supported ways routes get in. A route pushed straight into the
    # tree through the `routes` getter bypasses both; that path degrades to the
    # pre-405 answer of `404` rather than reporting a wrong `Allow`.
    #
    # A `ws` route is reported as `GET`: the opening handshake is a `GET`
    # (RFC 6455 §4.1), so a path carrying one does support the method. It gets
    # no `HEAD` - the upgrade is the only thing served there, and
    # `Kemal::WebSocketHandler` answers nothing else. Probe WebSocket routes
    # separately so an app with no HTTP routes still advertises GET. Skip the
    # lookup when no WebSocket routes exist or GET is already present.
    def allowed_methods(path : String) : Array(String)
      methods = [] of String

      @probe_methods.each do |method|
        next if method == "HEAD" && methods.includes?("HEAD")
        next unless @routes.find(radix_path(method, path)).found?

        methods << method
        methods << "HEAD" if method == "GET"
      end

      ws = Kemal::WebSocketHandler::INSTANCE
      if !methods.includes?("GET") && !ws.routes.root.placeholder? && ws.lookup_ws_route(path).found?
        methods.unshift("GET")
      end

      methods
    end

    # :nodoc:
    # Any route at *path*, whatever its method. `Kemal::FilterHandler` runs its
    # router filters for a request no route serves.
    def route_on_path(path : String) : Route?
      @registered_methods.each do |method|
        lookup = @routes.find(radix_path(method, path))
        return lookup.payload if lookup.found?
      end
      nil
    end

    # Processes the route if it's a match. Otherwise renders 405 when the path
    # is routed for another method, and 404 when it is not routed at all.
    private def process_request(context)
      # A filter that already answered - `halt` - leaves nothing to route and
      # nothing to advertise, so this comes before the miss handling below and
      # spares it the per-verb probe.
      return if context.response.answered?

      # The route key below is the method concatenated with the path, so a method
      # that is not an RFC 9110 token - one carrying a `/` - decides for itself
      # where the one ends and the other begins: `GET/admin` + `/secret` builds the
      # same key as `GET` + `/admin/secret` and resolves to that route, while the
      # guards in front of it - `use "/prefix"`, `only`/`exclude`,
      # `before_*`/`after_*` - all match on `request.path` and see only `/secret`
      # (#820). A request-target that does not start with `/` moves the boundary
      # the other way: `GE` + `T/admin/secret` builds the key of `GET` +
      # `/admin/secret`. `lookup_route` resolves neither; they are refused here,
      # so nothing routes on a method and a path that cannot both be believed.
      # An absolute-form, authority-form (`CONNECT`) or `OPTIONS *` target is well
      # formed, routed nowhere and answered below like any other path without a route.
      #
      # The connection does not get to carry another request either: a request line
      # Kemal reads one way and an intermediary in front of it reads another is the
      # parsing disagreement request smuggling is built on (RFC 9112 §11.2), and
      # `close` is the signal for ending it (§9.6). The header survives a custom
      # `error 400`, which `Kemal::ExceptionHandler` dispatches without touching
      # response headers.
      request = context.request
      if !Utils.valid_method?(request.method) || Utils.malformed_request_target?(request.method, request.kemal_path)
        context.response.headers["Connection"] = "close"
        raise Kemal::Exceptions::BadRequest.new
      end

      unless context.route_found?
        # RFC 9110 §15.5.6: an existing resource that does not support the
        # request method is a 405, not a 404.
        allowed = allowed_methods(context.request.path)
        # A method that is itself allowed cannot be the reason this missed, so
        # answering "405, Allow: GET" to a `GET` would be nonsense. This happens
        # on a `ws` path reached without an `Upgrade` header: the handshake verb
        # is allowed there, this particular request just is not a handshake.
        # Falls through to the 404 that predates 405 handling.
        unless allowed.empty? || allowed.includes?(context.request.method)
          raise Kemal::Exceptions::MethodNotAllowed.new(context, allowed)
        end
        raise Kemal::Exceptions::RouteNotFound.new(context)
      end

      validate_query_request!(context.request)
      content = context.route.handler.call(context)

      if !Kemal.config.error_handlers.empty? && Kemal.config.error_handlers.has_key?(context.response.status_code)
        raise Kemal::Exceptions::CustomException.new(context)
      end

      context.response.print(content)

      context
    end

    # RFC 10008 requires failing a QUERY request whose content lacks a media
    # type. Only the missing-header case is enforced here; rejecting
    # unsupported or unprocessable media types (415/406/422) is up to the
    # application.
    private def validate_query_request!(request : HTTP::Request)
      return unless request.method == "QUERY"
      return if request.headers["Content-Type"]?.presence
      raise Kemal::Exceptions::InvalidQueryRequest.new if request_has_body?(request)
    end

    # Body presence follows RFC 9112 message framing: Transfer-Encoding takes
    # precedence over Content-Length, and an unparsable Content-Length falls
    # back to how the request was actually framed.
    private def request_has_body?(request : HTTP::Request) : Bool
      return true if request.headers["Transfer-Encoding"]?.try(&.downcase.includes?("chunked"))
      if length = request.headers["Content-Length"]?.try(&.to_i64?)
        return length > 0
      end
      !request.body.nil?
    end

    private def radix_path(method, path)
      "/#{method}#{path}"
    end
  end
end
