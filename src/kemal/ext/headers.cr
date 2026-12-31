struct HTTP::Headers
  # :nodoc:
  # The public iterator materializes an Array for every single-valued
  # header. On the wire each value is written as a separate field.
  def each_kemal_field(&)
    @hash.each do |key, values|
      if values.is_a?(String)
        yield key.name, values
      else
        values.each { |value| yield key.name, value }
      end
    end
  end
end
