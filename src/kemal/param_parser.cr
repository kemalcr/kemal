module Kemal
  # Parses the request contents including query_params and body
  # and converts them into a params hash which you can use within
  # the environment context.
  class ParamParser
    private class LimitedBodyIO < IO
      @closed = false
      @bytes_read = 0_i64

      def initialize(@io : IO, limit : Int32)
        @limit = limit.to_i64
      end

      def read(slice : Bytes) : Int32
        check_open

        bytes_read = @io.read(slice)
        increment_bytes_read(bytes_read.to_i64)
        bytes_read
      end

      def read_byte : UInt8?
        check_open

        byte = @io.read_byte
        increment_bytes_read(1_i64) if byte
        byte
      end

      def peek : Bytes?
        check_open
        @io.peek
      end

      def skip(bytes_count) : Nil
        check_open

        @io.skip(bytes_count)
        increment_bytes_read(bytes_count.to_i64)
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new "Can't write to LimitedBodyIO"
      end

      def close : Nil
        @closed = true
      end

      private def increment_bytes_read(bytes_count : Int64)
        return if bytes_count <= 0

        @bytes_read += bytes_count
        raise Exceptions::PayloadTooLarge.new if @bytes_read > @limit
      end
    end

    URL_ENCODED_FORM = "application/x-www-form-urlencoded"
    APPLICATION_JSON = "application/json"
    MULTIPART_FORM   = "multipart/form-data"
    PARTS            = %w[url query body json files]
    # :nodoc:
    alias AllParamTypes = String | Int64 | Float64 | Bool | Hash(String, JSON::Any) | Array(JSON::Any)?

    # A request that only reads URL params needs none of the other collections.
    getter query : HTTP::Params { parse_params(@request.query.to_s) }
    getter json : Hash(String, AllParamTypes) { parse_json }

    # Keep partial uploads reachable for cleanup even if parsing later fails.
    private getter single_files : Hash(String, FileUpload) { {} of String => FileUpload }
    private getter grouped_files : Hash(String, Array(FileUpload)) { {} of String => Array(FileUpload) }
    private getter form_fields : HTTP::Params { HTTP::Params.new }

    def files
      parse_files
      single_files
    end

    # Files uploaded under a `name[]` field, every part of each. Parses the request body
    # on first access, like `files`.
    def all_files
      parse_files
      grouped_files
    end

    @url : Hash(String, String)?

    def initialize(@request : HTTP::Request, url : Hash(String, String)? = nil)
      # Own a copy so in-place URI decode cannot mutate a shared/cached Radix params hash.
      @url = url.try(&.dup)
      @url_parsed = false
      @files_parsed = false
      @cached_body = nil
    end

    # Returns the raw request body, read and cached on first access, so several
    # handlers can look at it without consuming the IO. Subject to
    # `Kemal.config.max_request_body_size` like every other read of the body.
    #
    # A `multipart/form-data` body is the one exception: `parse_files` streams it
    # part by part, and reading it whole here would consume the stream those parts
    # come from. It returns `""` for such a request; use `files` and `body` instead.
    def raw_body : String
      read_raw_body(check_multipart: true)
    end

    # Form and JSON parsers already checked the media type.
    private def read_raw_body(*, check_multipart : Bool = false) : String
      if cached = @cached_body
        return cached
      end

      return @cached_body = "" if check_multipart && media_type == MULTIPART_FORM

      validate_content_length!
      @cached_body = if body_io = @request.body
                       read_body_with_limit(body_io)
                     else
                       ""
                     end
    end

    # The media type of the request's `Content-Type` - lowercased, without its
    # parameters - or `nil` when the request has none.
    private def media_type : String?
      return unless value = @request.headers["Content-Type"]?

      # Common parameterized media types need no slice or case conversion.
      return APPLICATION_JSON if value.starts_with?("application/json;")
      return URL_ENCODED_FORM if value.starts_with?("application/x-www-form-urlencoded;")
      return MULTIPART_FORM if value.starts_with?("multipart/form-data;")

      if separator = value.byte_index(';')
        value = value.byte_slice(0, separator)
      end
      value.strip.downcase
    end

    # `application/json`, or a structured-syntax suffix type such as
    # `application/vnd.api+json` or `application/ld+json` (RFC 6839).
    private def json_body? : Bool
      type = media_type
      return false unless type

      type == APPLICATION_JSON || (type.starts_with?("application/") && type.ends_with?("+json"))
    end

    def cleanup_temporary_files
      @single_files.try &.each_value &.cleanup
      @grouped_files.try &.each_value do |file_uploads|
        file_uploads.each &.cleanup
      end
    end

    # Updates url params (e.g. after request method override). Used by Context#invalidate_route_cache.
    def update_url_params(new_url : Hash(String, String))
      @url = new_url.dup
      @url_parsed = false
    end

    def url
      url = @url ||= {} of String => String
      unless @url_parsed
        url.transform_values! { |value| URI.decode(value) }
        @url_parsed = true
      end
      url
    end

    getter body : HTTP::Params do
      case media_type
      when URL_ENCODED_FORM
        parse_params(read_raw_body)
      when MULTIPART_FORM
        parse_files
        form_fields
      else
        HTTP::Params.new
      end
    end

    # Unescaped components are already contiguous in the source. Keep
    # decoding and semicolon handling in the standard library.
    private def parse_params(query : String) : HTTP::Params
      return HTTP::Params.parse(query) if query.includes?('%') || query.includes?('+') || query.includes?(';')

      pairs = {} of String => Array(String)
      start = 0
      equals = nil
      query.to_slice.each_with_index do |byte, index|
        case byte
        when '='.ord
          equals ||= index
        when '&'.ord
          add_pair(pairs, query, start, index, equals)
          start = index + 1
          equals = nil
        end
      end
      add_pair(pairs, query, start, query.bytesize, equals)
      HTTP::Params.new(pairs)
    end

    private def add_pair(pairs, query, start, finish, equals)
      return if start == finish
      key = query.byte_slice(start, (equals || finish) - start)
      value = equals ? query.byte_slice(equals + 1, finish - equals - 1) : ""
      (pairs[key] ||= Array(String).new(1)) << value
    end

    private def parse_files
      return if @files_parsed

      validate_content_length!

      uploads = 0
      in_part = false
      HTTP::FormData.parse(multipart_body_with_limit, multipart_boundary) do |upload|
        next unless upload
        in_part = true

        filename = upload.filename
        name = upload.name

        if !filename.nil?
          # Checked before the part is spooled, so the request is refused with what it
          # has already cost, not one temporary file more. Those are cleaned up with the
          # request like any other upload.
          uploads += 1
          if uploads > (limit = Kemal.config.max_file_uploads)
            raise Exceptions::PayloadTooLarge.new("Too many file parts (max #{limit})")
          end

          if name.ends_with?("[]")
            (grouped_files[name] ||= [] of FileUpload) << FileUpload.new(upload)
          else
            # A later part with the same name replaces the earlier one. The replaced
            # upload leaves the parser here and is no longer reachable by cleanup, so it
            # is unwound now rather than left on disk.
            single_files[name]?.try &.cleanup
            single_files[name] = FileUpload.new(upload)
          end
        else
          form_fields.add(name, read_body_with_limit(upload.body, multipart_form_field_limit))
        end
        in_part = false
      end

      @files_parsed = true
    rescue ex : Exceptions::PayloadTooLarge | IO::Error
      raise ex
    rescue ex : HTTP::FormData::Error | MIME::Multipart::Error
      # Only the stdlib raises these, even while `in_part` is set: when a part's block raises,
      # the parser drains the part in an `ensure`, and on a truncated body that `ensure`
      # raises a `Multipart::Error` that replaces the block's exception.
      raise Kemal::Exceptions::BadRequest.new(cause: ex)
    rescue ex
      # Outside a part, only the stdlib is reading the body, and it does not keep its parse
      # errors to `FormData::Error`: a malformed part header raises `ArgumentError`,
      # `IndexError`, `Time::Error` or a bare `Exception`. Inside one, the error is Kemal's own.
      raise ex if in_part
      raise Kemal::Exceptions::BadRequest.new(cause: ex)
    end

    private alias JSONParams = Hash(String, AllParamTypes)

    # Short, flat string maps can be read directly into params. Limit
    # speculation on other documents and delegate all escaping, UTF-8,
    # nested values and malformed input to the standard JSON parser.
    private struct StringObject
      @pos = 0

      def initialize(@source : String)
      end

      # Store only byte offsets until the whole object matches. A late
      # fallback can then use the standard parser without discarding strings.
      # Bound stack storage to 512 bytes (32 pairs of spans).
      private alias Span = Tuple(Int32, Int32)

      def parse : JSONParams?
        return if @source.bytesize > 4096 || !consume('{')
        return unless possible_string_map?

        fields = StaticArray(Tuple(Span, Span), 32).new({ {0, 0}, {0, 0} })
        count = 0
        overflow = nil
        valid = each_pair do |start, key, value|
          if count < fields.size
            fields[count] = {key, value}
          else
            overflow ||= start
          end
          count += 1
        end
        return unless valid

        # Explicit capacity starts at eight slots, while the default hash
        # only uses four for small objects.
        params = count <= 4 ? JSONParams.new : JSONParams.new(initial_capacity: count)
        Math.min(count, fields.size).times do |i|
          key, value = fields[i]
          params[@source.byte_slice(*key)] = @source.byte_slice(*value)
        end
        # Only revisit the validated suffix that did not fit on the stack.
        if start = overflow
          @pos = start
          each_pair do |_, key, value|
            params[@source.byte_slice(*key)] = @source.byte_slice(*value)
          end
        end
        params
      end

      private def each_pair(&) : Bool
        loop do
          start = @pos
          key = string_span
          return false unless key && consume(':')
          value = string_span
          return false unless value
          yield start, key, value
          break unless consume(',')
        end
        return false unless consume('}')
        skip_space
        @pos == @source.bytesize
      end

      private def possible_string_map? : Bool
        # A compact object ending in a non-string value can fall back
        # before scanning a long prefix. Whitespace still goes through parsing.
        if @source.ends_with?('}')
          last = @source.byte_at(@source.bytesize - 2)
          return false unless last == '"'.ord || space?(last)
        end
        !@source.includes?('[') && @source.byte_index('{', @pos).nil?
      end

      private def string_span : Span?
        return unless consume('"')
        start = @pos
        while byte = @source.byte_at?(@pos)
          @pos += 1
          return {start, @pos - start - 1} if byte == '"'.ord
          return if byte == '\\'.ord || byte < 32 || byte >= 127
        end
      end

      private def consume(char : Char) : Bool
        skip_space
        return false unless @source.byte_at?(@pos) == char.ord
        @pos += 1
        true
      end

      private def space?(byte)
        byte == ' '.ord || byte == '\t'.ord || byte == '\n'.ord || byte == '\r'.ord
      end

      private def skip_space
        while byte = @source.byte_at?(@pos)
          break unless space?(byte)
          @pos += 1
        end
      end
    end

    # Parses JSON request body if Content-Type is `application/json`.
    #
    # - If request body is a JSON `Hash` then all the params are parsed and added into `params`.
    # - If request body is a JSON `Array` it's added into `params` as `_json` and can be accessed like `params["_json"]`.
    private def parse_json
      return JSONParams.new unless json_body?

      body_str = read_raw_body
      return JSONParams.new if body_str.empty?

      if params = StringObject.new(body_str).parse
        return params
      end

      case json = JSON.parse(body_str).raw
      when Hash
        params = json.size <= 4 ? JSONParams.new : JSONParams.new(initial_capacity: json.size)
        json.each do |key, value|
          params[key] = value.raw
        end
        params
      when Array
        {"_json" => json} of String => AllParamTypes
      else
        JSONParams.new
      end
    rescue ex : JSON::ParseException
      raise Kemal::Exceptions::BadRequest.new(cause: ex)
    end

    private def validate_content_length!
      return unless length_str = @request.headers["Content-Length"]?
      return unless length = length_str.to_i?
      return if length <= Kemal.config.max_request_body_size

      raise Exceptions::PayloadTooLarge.new
    end

    private def read_body_with_limit(io : IO, limit : Int32 = Kemal.config.max_request_body_size) : String
      # A fixed-length body may already fit in the connection buffer.
      # Copy it before advancing the IO, which can invalidate the peeked slice.
      if io.is_a?(IO::Sized) && io.read_remaining <= limit
        if (bytes = io.peek) && bytes.size == io.read_remaining
          body = String.new(bytes)
          io.skip(bytes.size)
          return body
        end
      end

      String.build do |str|
        bytes_read = IO.copy(io, str, limit.to_i64 + 1)
        if bytes_read > limit
          raise Exceptions::PayloadTooLarge.new
        end
      end
    end

    private def multipart_form_field_limit : Int32
      Kemal.config.max_multipart_form_field_size
    end

    private def multipart_body_with_limit : IO
      body = @request.body
      raise HTTP::FormData::Error.new("Cannot extract form-data from HTTP request: body is empty") unless body

      LimitedBodyIO.new(body, Kemal.config.max_request_body_size)
    end

    private def multipart_boundary : String
      content_type = @request.headers["Content-Type"]?
      boundary = content_type.try { |header| MIME::Multipart.parse_boundary(header) }
      raise HTTP::FormData::Error.new("Cannot extract form-data from HTTP request: could not find boundary in Content-Type") unless boundary

      boundary
    end
  end
end
