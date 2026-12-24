class HTTP::Server::Response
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
end
