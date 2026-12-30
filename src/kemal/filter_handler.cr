module Kemal
  # :nodoc:
  class FilterHandler
    include HTTP::Handler
    INSTANCE = new

    # Path spellings that mean "every request path": `before_all` registers
    # on "*" while `before_all "/*"` registers on "/*". Both are normalized
    # into @global_filters at registration time and never enter the radix
    # tree, so a path lookup can never match them a second time (#757).
    private WILDCARD_PATHS = {"*", "/*"}

    # :nodoc:
    # The filters a `Kemal::Router` attached to one of its routes, keyed by
    # `filter_key` like the global ones. They travel with the `Route` or
    # `Kemal::WebSocket` they guard instead of entering the radix tree below:
    # that tree ran the single best match for the request path, so a router's
    # key was hidden by any more specific key - a top-level filter or another
    # router's - and the guard silently did not run.
    alias ScopedFilters = Hash(String, Array(FilterBlock))

    @tree : Radix::Tree(Array(FilterBlock))

    # Hash cache for exact path filters to avoid repeated tree lookups
    # Key format: "/#{type}/#{verb}/#{path}" (e.g., "/before/ALL//api")
    @exact_filters : Hash(String, Array(FilterBlock))

    # Global filters (`before_all` / `after_all`), keyed by "#{type}/#{verb}"
    @global_filters : Hash(String, Array(FilterBlock))

    # Path filters, keyed by "#{type}/#{verb}" like the global ones: one
    # single-key radix tree per filter path, in the order the paths were first
    # registered. They used to share @tree, which runs only the best match for
    # a request path, so a broader guard such as `before_all "/api/*"` was
    # skipped wherever a more specific filter path like "/api/public" matched
    # too. Asking each path's own tree keeps what one filter path matches as
    # radix defines it, and runs every match.
    #
    # Each tree comes with the literal start of its key: everything before the
    # first `:` or `*`, less a trailing `/` so the trailing-slash tolerance of
    # radix still matches. A request path that does not start with it cannot
    # match, and is turned away without `Radix::Tree#find`, which allocates a
    # result and a params hash on every call.
    @path_filters = Hash(String, Array(PathFilter)).new

    private class PathFilter
      getter blocks : Array(FilterBlock)
      @literal : String
      @prefix : String
      @terminal_param : Bool
      @match_full_key : Bool

      def initialize(key : String, @path : String, @blocks : Array(FilterBlock))
        @tree = Radix::Tree(Bool).new
        @tree.add key, true
        marker = key.byte_index(/[:*]/) || key.bytesize
        # Only the request path varies within a verb/type bucket. A custom
        # verb containing a Radix marker still needs the entire key.
        offset = key.bytesize - @path.bytesize
        @match_full_key = marker < offset
        @literal = @match_full_key ? "" : key.byte_slice(offset, marker - offset)
        @prefix = @literal.rchop('/')
        @terminal_param = @tree.root.named? && !key.byte_index('/', marker)
      end

      def matches?(path : String, &) : Bool
        return @tree.find(yield).found? if @match_full_key
        return false unless path.starts_with?(@prefix)

        # A single-key tree has no competing routes. Only the match matters,
        # so skip building unused Radix params for these unambiguous hits.
        return true if path == @path
        if path.starts_with?(@literal)
          return true if @tree.root.glob?
          if @terminal_param && path.bytesize > @literal.bytesize
            return true unless path.byte_index('/', @literal.bytesize)
          end
        end

        # Leave empty segments, trailing slashes and compound patterns to Radix.
        @tree.find(yield).found?
      end
    end

    # Path filters no longer enter this tree - it would refuse some
    # combinations of them (`Radix::Tree::SharedKeyError`) that the per-path
    # trees take - so it stays empty; `tree=` resets every filter.
    def tree
      @tree
    end

    def tree=(tree : Radix::Tree(Array(FilterBlock)))
      @tree = tree
      @exact_filters = Hash(String, Array(FilterBlock)).new
      @global_filters = Hash(String, Array(FilterBlock)).new
      @path_filters = Hash(String, Array(PathFilter)).new
      @router_filters = false
    end

    # This middleware is lazily instantiated and added to the handlers as soon as a call to `after_X` or `before_X` is made.
    def initialize
      @tree = Radix::Tree(Array(FilterBlock)).new
      @exact_filters = Hash(String, Array(FilterBlock)).new
      @global_filters = Hash(String, Array(FilterBlock)).new
      @router_filters = false
      Kemal.config.add_filter_handler(self)
    end

    # The call order of the filters is `before_all -> before_x -> X -> after_x -> after_all`.
    def call(context : HTTP::Server::Context)
      # The handshake test is `Kemal::WebSocketHandler`'s own, so the two cannot
      # disagree on whether this request is the one that gets upgraded.
      handshake = Kemal::WebSocketHandler.handshake?(context)

      if !handshake && !context.route_found?
        # A request that matched no route still gets the `before_all` filters: it
        # ends in a 404 or 405 page, and the setup those expect - an
        # authentication check above all - is the same a route gets. This used
        # to depend on whether a custom `error 404`/`405` handler was registered,
        # which `Kemal.run` does outside the `test` environment and nothing does
        # inside it, so a `before_all` guard ran in production and not under spec.
        # The router `before` filters of a route on the path run too, so a router
        # guard or CORS preflight answer covers the methods it does not serve.
        call_block_for_path_type("ALL", context.request.path, :before, context, unrouted_filters(context))
        return call_next(context)
      end

      # A `HEAD` request with no `HEAD` route of its own runs the `GET` handler, so
      # the `GET` filters have to run with it - dispatching on the request method
      # alone let `HEAD /admin/users` bypass a `before_get` authentication filter
      # and slip past `after_get` audit logging. Filters registered for `HEAD`
      # still run, and a route registered explicitly for `HEAD` adds nothing.
      method = context.request.method
      route_method = context.effective_route_method

      # A WebSocket handshake is a `GET` for its `ws` route, so the `GET` filters
      # guard it - top-level and the router's - even where an HTTP route shares
      # the path: the upgrade is what serves the request. Without them a
      # `before_get` guard let the upgrade through. A handshake a filter refuses
      # closes the connection like any other refused upgrade; on a 101 the
      # stdlib replaces the header with `Upgrade`.
      if handshake
        scoped = context.websocket.filters
        context.response.headers["Connection"] = "close"
      else
        scoped = context.route.filters
      end

      call_block_for_path_type("ALL", context.request.path, :before, context, scoped)
      call_block_for_path_type(method, context.request.path, :before, context, scoped)
      call_block_for_path_type(route_method, context.request.path, :before, context, scoped) unless route_method == method
      if Kemal.config.error_handlers.has_key?(context.response.status_code)
        raise Kemal::Exceptions::CustomException.new(context)
      end

      # `after` filters would run once the 101 is on the wire, where writing to
      # the response breaks the connection.
      return call_next(context) if handshake

      call_next(context)
      call_block_for_path_type(route_method, context.request.path, :after, context, scoped) unless route_method == method
      call_block_for_path_type(method, context.request.path, :after, context, scoped)
      call_block_for_path_type("ALL", context.request.path, :after, context, scoped)
      context
    end

    # :nodoc:
    # This shouldn't be called directly, it's not private because I need to call it for testing purpose since I can't call the macros in the spec.
    #
    # Registers a filter block for the given verb/path/type combination.
    # Global paths ("*" and "/*") are stored in @global_filters, everything
    # else gets its own single-key radix tree in @path_filters, with an
    # @exact_filters hash cache for O(1) lookup when adding multiple filters to
    # the same path.
    def _add_route_filter(verb : String, path, type, &block : HTTP::Server::Context -> _)
      _add_route_filter verb, path, type, FilterBlock.new(&block)
    end

    # :nodoc:
    def _add_route_filter(verb : String, path, type, filter : FilterBlock)
      register

      filter_key = FilterHandler.filter_key(verb, type)
      if WILDCARD_PATHS.includes?(path)
        if filters = @global_filters[filter_key]?
          filters << filter
        else
          @global_filters[filter_key] = [filter]
        end

        return
      end

      key = radix_path(filter_key, path)

      if filters = @exact_filters[key]?
        filters << filter
      else
        filters = [filter]
        (@path_filters[filter_key] ||= [] of PathFilter) << PathFilter.new(key, path, filters)
        @exact_filters[key] = filters
      end
    end

    # This can be called directly but it's simpler to just use the macros,
    # it will check if another filter is not already defined for this
    # verb/path/type and proceed to call `add_route_filter`
    def before(verb : String, path : String = "*", &block : HTTP::Server::Context -> _)
      _add_route_filter verb, path, :before, &block
    end

    # This can be called directly but it's simpler to just use the macros,
    # it will check if another filter is not already defined for this
    # verb/path/type and proceed to call `add_route_filter`
    def after(verb : String, path : String = "*", &block : HTTP::Server::Context -> _)
      _add_route_filter verb, path, :after, &block
    end

    # :nodoc:
    # Puts this handler in the handler chain, unless it is there already (specs
    # clear the chain between examples).
    def register : Nil
      Kemal.config.add_filter_handler(self) unless Kemal::Config::FILTER_HANDLERS.includes?(self)
    end

    # :nodoc:
    # Called by `Kemal::Router` once it attaches filters to its routes.
    def register_router_filters : Nil
      @router_filters = true
      register
    end

    # The router filters of a route on the request path, for a request no route
    # serves. Only looked up once a router has filters: it probes every
    # registered method, on every miss.
    private def unrouted_filters(context : HTTP::Server::Context) : ScopedFilters?
      return unless @router_filters

      if route = Kemal::RouteHandler::INSTANCE.route_on_path(context.request.path)
        route.filters
      elsif context.ws_route_found?
        context.websocket.filters
      end
    end

    # Executes filters for a given path.
    #
    # Execution order:
    # 1. Global filters (`before_all` / `after_all`) - always run, exactly once
    # 2. Path-specific filters - every filter path matching the request path,
    #    in the order the paths were first registered
    # 3. The matched route's own router filters (*scoped*)
    #
    # A `before` filter that closed the response - `halt`, `redirect` - answered
    # the request, like the route handler it keeps from running, so no `before`
    # filter after it runs, in this call or the next: they would only write to a
    # closed response, and do work for a request a guard refused. `after`
    # filters all run, so a refused request still reaches `after_all` logging.
    #
    # Global filters never enter the radix tree, so the path lookup below
    # cannot match them again - duplicate execution is structurally impossible.
    private def call_block_for_path_type(verb : String?, path : String, type, context : HTTP::Server::Context, scoped : ScopedFilters? = nil)
      return if halted?(type, context)

      key = FilterHandler.filter_key(verb, type)
      if global_filters = @global_filters[key]?
        run_filters(global_filters, type, context)
      end

      # Share one full key across the filters that need the Radix fallback.
      # Simple matches and prefix misses only inspect the path.
      if path_trees = @path_filters[key]?
        radix_key = nil
        ran = nil
        path_trees.each do |filter|
          next unless filter.matches?(path) { radix_key ||= radix_path(key, path) }

          filter.blocks.each do |block|
            return if halted?(type, context)
            # A block registered for several paths at once - `before_all
            # ["/admin", "/admin/*"]` - runs once, however many of them match.
            if block.shared?
              next if (ran ||= [] of FilterBlock).includes?(block)
              ran << block
            end
            block.call(context)
          end
        end
      end

      if scoped && (blocks = scoped[key]?)
        run_filters(blocks, type, context)
      end
    end

    private def run_filters(blocks : Array(FilterBlock), type : Symbol, context : HTTP::Server::Context) : Nil
      blocks.each do |block|
        return if halted?(type, context)
        block.call(context)
      end
    end

    private def halted?(type : Symbol, context : HTTP::Server::Context) : Bool
      type == :before && context.response.answered?
    end

    private def radix_path(key : String, path : String)
      "/#{key}/#{path}"
    end

    # :nodoc:
    def self.filter_key(verb : String?, type : Symbol) : String
      # Dispatch looks up ALL and the request method both before and after the
      # route. Reuse literal keys for these lookups without caching custom verbs.
      {% for method in FILTER_METHODS + ["head"] %}
        if verb == {{ method.upcase }}
          return {{ "before/" + method.upcase }} if type == :before
          return {{ "after/" + method.upcase }} if type == :after
        end
      {% end %}
      "#{type}/#{verb}"
    end

    # :nodoc:
    class FilterBlock
      property block : HTTP::Server::Context -> String
      # Registered for several paths at once, see `call_block_for_path_type`.
      getter? shared : Bool

      def initialize(@shared = false, &block : HTTP::Server::Context -> _)
        @block = ->(context : HTTP::Server::Context) { block.call(context).to_s }
      end

      def call(context : HTTP::Server::Context)
        @block.call(context)
      end
    end
  end
end
