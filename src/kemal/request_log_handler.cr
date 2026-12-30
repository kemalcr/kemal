module Kemal
  # :nodoc:
  class RequestLogHandler
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      elapsed_time = Time.measure { call_next(context) }
      Log.info do
        String.build do |io|
          io << context.response.status_code << ' ' << context.request.method << ' ' << context.request.resource << ' '
          millis = elapsed_time.total_milliseconds
          if millis >= 1
            io << millis.round(2) << "ms"
          else
            io << (millis * 1000).round(2) << "µs"
          end
        end
      end
      context
    end
  end
end
