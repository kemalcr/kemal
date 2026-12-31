class HTTP::Request
  # :nodoc:
  # Routing only needs the path. Avoid creating a URI for short, plain
  # origin-form targets. Always respect edits to a materialized URI.
  def kemal_path : String
    return path if @uri || self.class != HTTP::Request
    target = @resource
    return path if target.bytesize > 256 || target.starts_with?("//")
    return path unless target.starts_with?('/')
    target.each_byte do |byte|
      return path if byte == '?'.ord || byte == '#'.ord || byte <= 32 || byte >= 127
    end
    target
  end
end
