module Kemal
  # :nodoc:
  # The `only` or the `exclude` rules declared in the body of one class.
  #
  # It is not in `HandlerInterface`, where its name would hide a constant of the
  # app from every handler.
  record HandlerRules, class_name : String, tree : Radix::Tree(String), prefixes : Hash(String, Array({String, String})) do
    # Where the search for rules ends: no class up the chain declared any.
    NONE = new("", Radix::Tree(String).new, {} of String => Array({String, String}))

    def empty? : Bool
      tree.root.placeholder? && !prefixes.has_key?(class_name)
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
  # inherited `exclude` rules.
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
    macro __setup_handler_rules
      @@only_routes_tree = Radix::Tree(String).new
      @@exclude_routes_tree = Radix::Tree(String).new
      # class_name => [{method, prefix}, ...] — grouped to avoid scanning other handlers' rules
      @@only_path_prefixes = {} of String => Array({String, String})
      @@exclude_path_prefixes = {} of String => Array({String, String})

      __declare_handler_rules

      {% if @type.module? %}
        macro included
          __setup_handler_rules
        end
      {% else %}
        macro inherited
          __declare_handler_rules
        end
      {% end %}
    end

    # :nodoc:
    # Has the class it is called in look for its rules in its own variables first
    # and in its superclass's next. Every class has its own copy of the variables
    # above and starts with empty ones, so without this a subclass had no rules at
    # all: `class AdminAuth < Auth` let every request past the `only` of `Auth`.
    #
    # Shards such as kemal-basic-auth add to the trees themselves, under the same
    # `"Class/METHOD/path"` keys, so both have to keep their names and format.
    #
    # The constants are what tells the classes apart: a method finds the constant
    # of the class it is written in, but the class variable of the class it is
    # called on. A path to the class would not do, a `private` one has none.
    macro __declare_handler_rules
      {% for kind in %w[only exclude] %}
        {% unless @type.constants.map(&.stringify).includes?("KEMAL_#{kind.upcase.id}_RULES") %}
          # :nodoc:
          KEMAL_{{ kind.upcase.id }}_RULES = ::Kemal::HandlerRules.new({{ @type.stringify }}, @@{{ kind.id }}_routes_tree, @@{{ kind.id }}_path_prefixes)

          private def __{{ kind.id }}_rules : ::Kemal::HandlerRules
            KEMAL_{{ kind.upcase.id }}_RULES.empty? ? super : KEMAL_{{ kind.upcase.id }}_RULES
          end
        {% end %}
      {% end %}
    end

    private def __only_rules : HandlerRules
      HandlerRules::NONE
    end

    private def __exclude_rules : HandlerRules
      HandlerRules::NONE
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
    macro only(paths, method = "GET")
      ::Kemal::HandlerInterface.__add_handler_routes({{ @type.stringify }}, {{ paths }}, {{ method }}, @@only_routes_tree, @@only_path_prefixes)
    end

    # Excludes the handler from the given paths.
    #
    # Defaults to exact path match for `GET` only. Use `"*"` as *method* to
    # match all HTTP methods. Paths ending with `"/*"` match that prefix.
    #
    # ```
    # exclude ["/public"]
    # exclude ["/assets/*"], "*"
    # ```
    macro exclude(paths, method = "GET")
      ::Kemal::HandlerInterface.__add_handler_routes({{ @type.stringify }}, {{ paths }}, {{ method }}, @@exclude_routes_tree, @@exclude_path_prefixes)
    end

    # :nodoc:
    macro __add_handler_routes(class_name, paths, method, tree, prefixes)
      %class_name = {{ class_name }}
      %method = {{ method }}
      %radix_method = ::Kemal::HandlerInterface.radix_method(%method)
      %class_name_method = "#{%class_name}/#{%radix_method}"
      ({{ paths }}).each do |path|
        if path.ends_with?("/*")
          %prefix = path[0...-2]
          # Keep the public method marker (`"*"` / `"GET"` / …) for prefix rules;
          # only exact-route radix keys need the glob-safe sentinel.
          ({{ prefixes }}[%class_name] ||= [] of {String, String}) << { %method, %prefix }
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
      matches_scoped_routes?(env, __only_rules)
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
      matches_scoped_routes?(env, __exclude_rules)
    end

    private def matches_scoped_routes?(env : HTTP::Server::Context, rules : HandlerRules) : Bool
      path = env.request.path
      method = env.request.method

      # The rules are keyed on the method and the path run together, so a request
      # line whose two parts cannot both be believed - `GE T/metrics`,
      # `GET/metrics /` - would match the rules of the request line it imitates:
      # an `only ["/metrics"]` handler served it while a `use "/metrics"` guard
      # in front saw another path and stood aside. It matches no rule instead;
      # `Kemal::RouteHandler` refuses it with a 400 further down the chain.
      return false unless Utils.routable?(method, path)

      return true if rules.tree.find(radix_path(rules, ALL_METHODS_KEY, path)).found?

      return true if matches_verb?(rules, method, path)

      # A `HEAD` request with no `HEAD` route of its own runs the `GET` handler, so
      # a rule scoped to `GET` has to match it too - scoping on the request method
      # alone let `HEAD` skip authentication middleware the handler still ran
      # behind. Rules scoped to `HEAD` keep matching, and verbs that carry their
      # own handler are untouched: a `POST` rule still ignores `HEAD`.
      route_method = env.effective_route_method
      return true if route_method != method && matches_verb?(rules, route_method, path)

      false
    end

    private def matches_verb?(rules : HandlerRules, verb : String, path : String) : Bool
      return true if rules.tree.find(radix_path(rules, verb, path)).found?

      if prefixes = rules.prefixes[rules.class_name]?
        return true if prefixes.any? do |(rule_method, prefix)|
                         (rule_method == ALL_METHODS || rule_method == verb) && Utils.matches_path_prefix?(prefix, path)
                       end
      end

      false
    end

    private def radix_path(rules : HandlerRules, method : String, path : String)
      "#{rules.class_name}/#{method}#{path}"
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
