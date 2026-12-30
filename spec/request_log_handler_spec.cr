require "log/spec"
require "./spec_helper"

describe Kemal::RequestLogHandler do
  it "creates log message for each request" do
    Log.setup(:none)

    request = HTTP::Request.new("GET", "/items?id=42")
    response = HTTP::Server::Response.new(IO::Memory.new)
    context = HTTP::Server::Context.new(request, response)
    logger = Kemal::RequestLogHandler.new
    Log.capture do |logs|
      logger.call(context)
      logs.check(:info, /\A404 GET \/items\?id=42 \d+(?:\.\d+)?(?:µs|ms)\z/)
    end
  end
end
