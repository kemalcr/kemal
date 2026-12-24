module Kemal
  # `PathHandler` wraps a `HTTP::Handler` to only execute for specific path prefixes.
  #
  # ## Example
  #
  # ```
  # use "/api", AuthHandler.new
  # ```
  #
  # The handler will only execute for requests matching the path prefix:
  # - `/api` matches `/api`, `/api/users`, `/api/posts/1`
  # - `/api` does NOT match `/`, `/apiv2`, `/other`
  #
  # `/api/` and `/api/*` mean the same as `/api`; `/`, `/*` and an empty prefix
  # match every path. The prefix is compared literally, so one that does not start
  # with `/` or contains a `:param` or a `*glob` raises
  # `Kemal::Exceptions::InvalidPathPrefixException`.
  #
  # A handler instance belongs to one `use`: the wrapped handler continues down
  # the chain from where its wrapper sits, and that is one place.
  class PathHandler
    include HTTP::Handler

    getter path_prefix : String
    getter handler : HTTP::Handler

    def initialize(path_prefix : String, @handler : HTTP::Handler)
      @path_prefix = normalize(path_prefix)
    end

    # Links the wrapped handler to the rest of the chain once, when the chain is
    # built. It used to be re-pointed on every matching request, which under
    # parallel execution let one request re-aim it while another was about to
    # call through it.
    def next=(handler : (HTTP::Handler | HTTP::Handler::HandlerProc)?)
      @handler.next = handler
      super
    end

    def call(context : HTTP::Server::Context)
      if Utils.matches_path_prefix?(@path_prefix, context.request.path)
        @handler.call(context)
      else
        call_next(context)
      end
    end

    # A prefix that matches no request is refused while the app boots. It used to
    # be taken as it is, and the handler - an authentication check, say - silently
    # never ran: `use "/admin/*"` left `/admin/users` open.
    private def normalize(path_prefix : String) : String
      prefix = path_prefix.rstrip('/').rchop("/*").rstrip('/')
      return "/" if prefix.empty?

      if !Utils.path_starts_with_slash?(prefix) || prefix.includes?(':') || prefix.includes?('*')
        raise Exceptions::InvalidPathPrefixException.new(path_prefix)
      end
      prefix
    end
  end
end
