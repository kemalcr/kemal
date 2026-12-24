module Kemal
  # :nodoc:
  # The `only` or the `exclude` rules one class or module declared, and where to
  # look when it declared none.
  #
  # It is not in `HandlerInterface`, where its name would hide a constant of the
  # app from every handler.
  class HandlerRules
    # A path ending in `/*`. A `:param` or a `*glob` before that is matched the way
    # routes are, by a tree of its own: rules in a shared one can refuse each other.
    struct Prefix
      @tree : Radix::Tree(Bool)?

      def initialize(@method : String, @path : String)
        if @path.includes?(':') || @path.includes?('*')
          @tree = Radix::Tree(Bool).new.tap(&.add("#{@path}/*", true))
        end
      end

      def match?(verb : String, path : String) : Bool
        return false unless @method == HandlerInterface::ALL_METHODS || @method == verb

        (tree = @tree) ? tree.find(path).found? : Utils.matches_path_prefix?(@path, path)
      end
    end

    @modules = [] of HandlerRules

    # *tree* and *prefixes* are the class variables `only` and `exclude` add to.
    def initialize(@class_name : String, @tree : Radix::Tree(String), @prefixes : Hash(String, Array(Prefix)), @superclass : HandlerRules? = nil)
    end

    # The rules of a module stand in for missing ones before those of the
    # superclass do, the module included last first.
    def include(rules : HandlerRules) : Nil
      @modules.unshift rules
    end

    # The rules to go by: these if there are any, else the nearest inherited ones.
    def effective : HandlerRules?
      return self unless @tree.root.placeholder? && @prefixes.empty?

      @modules.each do |rules|
        if found = rules.effective
          return found
        end
      end
      @superclass.try &.effective
    end

    # *generics* are the names of the generic types among the class of the handler
    # and its ancestors. Rules a generic class declares in its body are filed under
    # `Guard(T)`, those it declares in a method under `Guard(String)`.
    def match?(verb : String, path : String, generics : Tuple) : Bool
      return true if match_name?(@class_name, verb, path)

      generics.each { |name| return true if match_name?(name, verb, path) }
      false
    end

    private def match_name?(name : String, verb : String, path : String) : Bool
      return true if @tree.find("#{name}/#{HandlerInterface.radix_method(verb)}#{path}").found?

      @prefixes[name]?.try(&.any?(&.match?(verb, path))) || false
    end
  end

  # Kemal::HandlerInterface provides helpful methods for use in middleware creation
  #
  # More specifically, `only`, `only_match?`, `exclude`, `exclude_match?`
  # allows one to define the conditional execution of custom handlers.
  #
  # By default, `only` / `exclude` match a single HTTP method (`GET`) and an
  # exact path. Pass `"*"` as the method to match all methods, and end a path
  # with `"/*"` for prefix matching (same rules as `PathHandler`).
  #
  # A `HEAD` request with no `HEAD` route of its own is served by the `GET`
  # route, so it matches a `GET` rule as well as a `HEAD` rule - the scope
  # follows the handler that runs, without dropping the request method.
  #
  # For middleware that should run for an entire path subtree on every method,
  # prefer `use "/admin", MyHandler.new` instead of `only`.
  #
  # A subclass goes by the rules of its superclass until it declares its own:
  # an `only` of its own replaces the inherited `only` rules, an `exclude` the
  # inherited `exclude` rules. `exclude [] of String` drops the inherited ones.
  #
  # NOTE: A module that includes this one brings along its `call`, which only hands
  # the request on. A handler that mixes such a module in has to define `call`
  # itself, or the one of its superclass does not run.
  #
  # To use, simply `include` it within your type.
  #
  # It is an implementation of `HTTP::Handler` and can be used anywhere that
  # requests an `HTTP::Handler` type.
  module HandlerInterface
    include HTTP::Handler

    # Public marker for "match every HTTP method" in `only` / `exclude`.
    ALL_METHODS = "*"

    # :nodoc:
    # Radix treats path segments starting with `*` as globs. The public
    # `ALL_METHODS` marker is rewritten to this sentinel in exact-route keys
    # so `only ["/admin"], "*"` stays path-exact.
    ALL_METHODS_KEY = "__ALL__"

    macro included
      __setup_handler_rules
    end

    # :nodoc:
    # Every class has its own copy of the class variables, and starts with empty
    # ones. Assigning them again in a class that has them crashes, so a class that
    # gets the interface a second time, from a module it mixes in, is left alone.
    macro __setup_handler_rules
      {% id = @type.name(generic_args: false).gsub(/::/, "__") %}
      {% unless @type.constants.map(&.stringify).includes?("KEMAL_ONLY_RULES_#{id}") %}
        @@only_routes_tree = Radix::Tree(String).new
        @@exclude_routes_tree = Radix::Tree(String).new
        # class_name => prefixes — grouped to avoid scanning other handlers' rules
        @@only_path_prefixes = {} of String => Array(::Kemal::HandlerRules::Prefix)
        @@exclude_path_prefixes = {} of String => Array(::Kemal::HandlerRules::Prefix)

        __declare_handler_rules

        {% if @type.module? %}
          macro included
            __setup_handler_rules
            __include_handler_rules({{ id }})
          end
        {% else %}
          macro inherited
            __declare_handler_rules(true)
          end
        {% end %}
      {% end %}
    end

    # :nodoc:
    # Links the rules of the class to those of its superclass. A subclass used to
    # go by its own class variables alone, so `class AdminAuth < Auth` had no rules
    # and let every request past the `only` of `Auth`.
    #
    # The constants carry the name of the class so that the one of the superclass
    # can be told from its own; the full path to the superclass would not do, a
    # `private` one has none. Shards such as kemal-basic-auth add to the trees
    # themselves, under `"Class/METHOD/path"` keys, so both have to stay as they are.
    macro __declare_handler_rules(inherited = false)
      {% id = @type.name(generic_args: false).gsub(/::/, "__") %}
      {% for kind in %w[only exclude] %}
        # :nodoc:
        KEMAL_{{ kind.upcase.id }}_RULES_{{ id }} = ::Kemal::HandlerRules.new(
          {{ @type.stringify.gsub(/\*/, "") }}, @@{{ kind.id }}_routes_tree, @@{{ kind.id }}_path_prefixes,
          {% if inherited %} KEMAL_{{ kind.upcase.id }}_RULES_{{ @type.superclass.name(generic_args: false).gsub(/::/, "__") }} {% end %}
        )

        private def __{{ kind.id }}_rules : ::Kemal::HandlerRules
          KEMAL_{{ kind.upcase.id }}_RULES_{{ id }}
        end
      {% end %}
    end

    # :nodoc:
    macro __include_handler_rules(module_id)
      {% id = @type.name(generic_args: false).gsub(/::/, "__") %}
      KEMAL_ONLY_RULES_{{ id }}.include KEMAL_ONLY_RULES_{{ module_id }}
      KEMAL_EXCLUDE_RULES_{{ id }}.include KEMAL_EXCLUDE_RULES_{{ module_id }}
    end

    # :nodoc:
    def self.radix_method(method : String) : String
      method == ALL_METHODS ? ALL_METHODS_KEY : method
    end

    # Restricts the handler to the given paths.
    #
    # Defaults to exact path match for `GET` only. Use `"*"` as *method* to
    # match all HTTP methods. Paths ending with `"/*"` match that prefix
    # (e.g. `"/admin/*"` matches `/admin` and `/admin/users`).
    #
    # ```
    # only ["/admin"]         # GET /admin
    # only ["/admin"], "POST" # POST /admin
    # only ["/admin"], "*"    # any method, exact /admin
    # only ["/admin/*"], "*"  # any method under /admin
    # ```
    #
    # Raises `Kemal::Exceptions::InvalidPathStartException` for a path that does not
    # start with `/`, which would match no request.
    macro only(paths, method = "GET")
      ::Kemal::HandlerInterface.__add_handler_routes("only", {{ @type.stringify.gsub(/\*/, "") }}, {{ paths }}, {{ method }}, @@only_routes_tree, @@only_path_prefixes)
    end

    # Excludes the handler from the given paths, in the same form as for `only`.
    #
    # Defaults to exact path match for `GET` only. Use `"*"` as *method* to
    # match all HTTP methods. Paths ending with `"/*"` match that prefix.
    #
    # ```
    # exclude ["/public"]
    # exclude ["/assets/*"], "*"
    # ```
    macro exclude(paths, method = "GET")
      ::Kemal::HandlerInterface.__add_handler_routes("exclude", {{ @type.stringify.gsub(/\*/, "") }}, {{ paths }}, {{ method }}, @@exclude_routes_tree, @@exclude_path_prefixes)
    end

    # :nodoc:
    macro __add_handler_routes(kind, class_name, paths, method, tree, prefixes)
      %class_name = {{ class_name }}
      %method = ({{ method }}).upcase
      %class_name_method = "#{%class_name}/#{::Kemal::HandlerInterface.radix_method(%method)}"
      # Set for an empty list as well, which declares that there are no rules.
      %prefixes = ({{ prefixes }}[%class_name] ||= [] of ::Kemal::HandlerRules::Prefix)
      ({{ paths }}).each do |path|
        unless path.starts_with?('/') || path.starts_with?('*')
          raise ::Kemal::Exceptions::InvalidPathStartException.new({{ kind }}, path)
        end

        if path.ends_with?("/*")
          # Keep the public method marker (`"*"` / `"GET"` / …) for prefix rules;
          # only exact-route radix keys need the glob-safe sentinel.
          %prefixes << ::Kemal::HandlerRules::Prefix.new(%method, path[0...-2])
        else
          {{ tree }}.add %class_name_method + path, '/' + %method + path
        end
      end
    end

    def call(context : HTTP::Server::Context)
      call_next(context)
    end

    # Processes the path based on `only` paths which is a `Array(String)`.
    # If the path is not found on `only` conditions the handler will continue processing.
    # If the path is found in `only` conditions it'll stop processing and will pass the request
    # to next handler.
    #
    # However this is not done automatically. All handlers must inherit from `Kemal::Handler`.
    #
    # ```
    # class OnlyHandler < Kemal::Handler
    #   only ["/"]
    #
    #   def call(env)
    #     return call_next(env) unless only_match?(env)
    #     puts "If the path is / i will be doing some processing here."
    #   end
    # end
    # ```
    def only_match?(env : HTTP::Server::Context)
      matches_scoped_routes?(env, __only_rules, __generic_handler_names)
    end

    # Processes the path based on `exclude` paths which is a `Array(String)`.
    # If the path is not found on `exclude` conditions the handler will continue processing.
    # If the path is found in `exclude` conditions it'll stop processing and will pass the request
    # to next handler.
    #
    # However this is not done automatically. All handlers must inherit from `Kemal::Handler`.
    #
    # ```
    # class ExcludeHandler < Kemal::Handler
    #   exclude ["/"]
    #
    #   def call(env)
    #     return call_next(env) if exclude_match?(env)
    #     puts "If the path is not / i will be doing some processing here."
    #   end
    # end
    # ```
    def exclude_match?(env : HTTP::Server::Context)
      matches_scoped_routes?(env, __exclude_rules, __generic_handler_names)
    end

    private def matches_scoped_routes?(env : HTTP::Server::Context, declared : HandlerRules, generics : Tuple) : Bool
      path = env.request.path
      method = env.request.method

      # The rules are keyed on the method and the path run together, so a request
      # line whose two parts cannot both be believed - `GE T/metrics`,
      # `GET/metrics /` - would match the rules of the request line it imitates:
      # an `only ["/metrics"]` handler served it while a `use "/metrics"` guard
      # in front saw another path and stood aside. It matches no rule instead;
      # `Kemal::RouteHandler` refuses it with a 400 further down the chain.
      return false unless Utils.routable?(method, path)

      return false unless rules = declared.effective

      return true if rules.match?(ALL_METHODS, path, generics) || rules.match?(method, path, generics)

      # A `HEAD` request with no `HEAD` route of its own runs the `GET` handler, so
      # a rule scoped to `GET` has to match it too - scoping on the request method
      # alone let `HEAD` skip authentication middleware the handler still ran
      # behind. Rules scoped to `HEAD` keep matching, and verbs that carry their
      # own handler are untouched: a `POST` rule still ignores `HEAD`.
      route_method = env.effective_route_method
      route_method != method && rules.match?(route_method, path, generics)
    end

    # See `HandlerRules#match?`.
    private def __generic_handler_names : Tuple
      {% begin %}
        Tuple.new({{ ([@type] + @type.ancestors).reject(&.type_vars.empty?).map(&.stringify).splat }})
      {% end %}
    end
  end

  # `Kemal::Handler` is an implementation of `HTTP::Handler`.
  #
  # It includes `HandlerInterface` to add the methods
  # `only`, `only_match?`, `exclude`, `exclude_match?`.
  # These methods are useful for the conditional execution of custom handlers .
  class Handler
    include HandlerInterface
  end
end
