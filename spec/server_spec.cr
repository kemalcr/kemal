require "./spec_helper"

private def pipeline_client(server, &)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  TCPSocket.open("127.0.0.1", address.port) do |client|
    client.read_timeout = 3.seconds
    client.write_timeout = 3.seconds
    yield client
  end
ensure
  server.close
end

private def pipeline_get(path)
  "GET #{path} HTTP/1.1\r\nHost: localhost\r\n\r\n"
end

describe Kemal::PipelineServer do
  it "requires explicit opt-in, including after a configuration reset" do
    Kemal::Config.new.pipeline_responses?.should be_false
    Kemal.config.pipeline_responses = true
    Kemal.config.pipeline_responses?.should be_true
    Kemal.config.clear
    Kemal.config.pipeline_responses?.should be_false
  end

  it "delivers an explicit flush before the handler returns" do
    proceed = Channel(Bool).new(1)
    server = Kemal::PipelineServer.new do |context|
      if context.request.path == "/stream"
        context.response.content_length = 6
        context.response << "abc"
        context.response.flush
        proceed.receive?
        context.response << "def"
      else
        context.response << "last"
      end
    end
    pipeline_client(server) do |client|
      client.print(pipeline_get("/stream") + pipeline_get("/last"))
      client.flush
      while line = client.gets
        break if line.empty?
      end
      client.read_string(3).should eq("abc")
      proceed.send(true)
      client.read_string(3).should eq("def")
      HTTP::Client::Response.from_io(client).body.should eq("last")
    end
  ensure
    proceed.try &.close
  end

  it "preserves body framing for pipelined POST requests" do
    server = Kemal::PipelineServer.new do |context|
      context.response << context.params.raw_body
    end
    pipeline_client(server) do |client|
      client.print("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\n\r\none" +
                   "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n3\r\ntwo\r\n0\r\n\r\n")
      client.flush
      HTTP::Client::Response.from_io(client).body.should eq("one")
      HTTP::Client::Response.from_io(client).body.should eq("two")
    end
  end

  it "delivers the first response even when the next request is incomplete" do
    server = Kemal::PipelineServer.new { |context| context.response << context.request.path }
    pipeline_client(server) do |client|
      client.print(pipeline_get("/one") + "GET /two")
      client.flush
      HTTP::Client::Response.from_io(client).body.should eq("/one")
      client << " HTTP/1.1\r\nHost: localhost\r\n\r\n"
      client.flush
      HTTP::Client::Response.from_io(client).body.should eq("/two")
    end
  end

  it "flushes pending bytes before a waiting handler can finish" do
    proceed = Channel(Bool).new(1)
    server = Kemal::PipelineServer.new do |context|
      proceed.receive? if context.request.path == "/wait"
      context.response << context.request.path
    end
    pipeline_client(server) do |client|
      client.print(pipeline_get("/first") + pipeline_get("/wait"))
      client.flush
      HTTP::Client::Response.from_io(client).body.should eq("/first")
      proceed.send(true)
      HTTP::Client::Response.from_io(client).body.should eq("/wait")
    end
  ensure
    proceed.try &.close
  end

  it "keeps responses in order across buffer boundaries and honors Connection close" do
    server = Kemal::PipelineServer.new do |context|
      context.response << context.request.path << ("x" * 2048)
    end
    pipeline_client(server) do |client|
      client.print(80.times.join { |i| pipeline_get("/#{i}") } +
                   "GET /end HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n" + pipeline_get("/extra"))
      client.flush
      80.times do |i|
        HTTP::Client::Response.from_io(client).body.should eq("/#{i}" + "x" * 2048)
      end
      HTTP::Client::Response.from_io(client).body.should eq("/end" + "x" * 2048)
      client.read_byte.should be_nil
    end
  end

  it "hands upgrades the original socket including buffered protocol bytes" do
    server = Kemal::PipelineServer.new do |context|
      if context.request.path == "/upgrade"
        context.response.status_code = 101
        context.response.headers["Connection"] = "Upgrade"
        context.response.headers["Upgrade"] = "example"
        context.response.upgrade do |io|
          io << (io.is_a?(TCPSocket) ? "socket" : "unexpected") << io.gets << "\n"
          io.flush
        end
      else
        context.response << "first"
      end
    end
    pipeline_client(server) do |client|
      client.print(pipeline_get("/first") + pipeline_get("/upgrade") + "data\n")
      client.flush
      HTTP::Client::Response.from_io(client).body.should eq("first")
      client.gets.should eq("HTTP/1.1 101 Switching Protocols")
      while line = client.gets
        break if line.empty?
      end
      client.gets.should eq("socketdata")
    end
  end
end
