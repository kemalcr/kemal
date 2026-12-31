class HTTP::Server::Response
  # :nodoc:
  def kemal_headers! : Nil
    @kemal_headers = true
  end

  @kemal_headers = false

  # Keep the standard wire format and header order, without wrapping
  # single values in temporary arrays. Leave unrelated servers alone.
  protected def write_headers
    return previous_def unless @kemal_headers

    @io << @version << ' ' << @status.code << ' ' << status_message << "\r\n"
    headers.each_kemal_field do |name, value|
      @io << name << ": " << value << "\r\n"
    end
    @io << "\r\n"
    @wrote_headers = true
  end

  # Returns `true` if the response headers have already been written to the
  # client. Once the headers are sent, the status code and headers can no
  # longer be modified.
  def headers_sent? : Bool
    wrote_headers?
  end

  # Whether the response has been closed, also when middleware wrapped its
  # output. The stdlib asks the outermost output only, and its compression
  # wrapper never says that it is closed: with `gzip true`, a request a filter
  # had refused with `halt` or `redirect` still ran the filters after it and its
  # route - the client saw the `401`, the route's side effects happened anyway.
  def closed? : Bool
    previous_def || @original_output.closed?
  end

  @answered = false

  # :nodoc:
  # Whether a handler has ended the response with `close`, as `halt` and
  # `redirect` do, so that nothing after it may serve the request. `closed?` does
  # not tell while middleware holds the output back: kemal-cache captures it in an
  # `IO` that ignores `close` and sends it once the rest of the chain is done, so
  # a refused request still ran its route, whose body went out after the refusal.
  def answered? : Bool
    @answered || closed?
  end

  # Closes the response, writing headers and body if that has not happened yet.
  def close : Nil
    @answered = true
    previous_def
  end

  # :nodoc:
  def reset : Nil
    @answered = false
    @kemal_headers = false
    previous_def
  end

  # Drops whatever body has been written but not yet sent, so that an error page
  # replaces it instead of following it. A body is buffered until the headers go
  # out, so this is possible exactly while `headers_sent?` is false; once they
  # have gone the body is on the wire and the caller has nothing left to decide.
  # Returns whether the body could be discarded.
  def discard_unsent_body : Bool
    return false if headers_sent?

    # The replacement has its own length. Only a wrapper still installed
    # on the output can apply the old coding to the new bytes.
    headers.delete("Content-Length")
    headers.delete("Content-Disposition")
    headers.delete("Content-Range")
    case output = @output
    when Output, Kemal::HeadRequestHandler::NullIO
      output.reset
      headers.delete("Content-Encoding")
    end
    true
  end

  # This override collides with the new stdlib of Crystal 1.3
  # See https://github.com/kemalcr/kemal/issues/627 for more details
  {% if compare_versions(Crystal::VERSION, "1.3.0") < 0 %}
    class Output
      def close
        unless response.wrote_headers? && !response.headers.has_key?("Content-Range")
          response.content_length = @out_count
        end

        ensure_headers_written

        previous_def
      end
    end
  {% end %}

  # Keep the original transport available to WebSockets and other upgrades.
  def upgrade(&block : IO ->) : Nil
    if (io = @io).is_a?(Kemal::PipelineIO)
      previous_def { block.call(io.release) }
    else
      previous_def(&block)
    end
  end

  class Output
    # Only batch implicit final writes. Explicit closes, flushes, upgrades
    # and streamed bodies keep their normal synchronous flush behavior.
    def close : Nil
      if (io = @io).is_a?(Kemal::PipelineIO) && !response.answered? && !response.wrote_headers?
        io.finishing = true
        begin
          previous_def
        ensure
          io.finishing = false
        end
      else
        previous_def
      end
    end
  end
end
