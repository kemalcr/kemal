# Local benchmark server for the HTTP load test. Run in release mode.
require "../src/kemal"

Kemal.config.logging = false
Kemal.config.serve_static = false
Kemal.config.env = "production"
{% if flag?(:bench_pipeline) %}
  Kemal.config.pipeline_responses = true
{% end %}

get "/plain" { "OK" }
get "/items/:id" { |env| env.params.url["id"] }
get "/search" { |env| env.params.query["q"] }
post "/json" { |env| env.params.json["value"].as(String) }

Kemal.run(0, trap_signal: false) do |config|
  server = config.server || raise "missing server"
  puts server.bind_tcp("127.0.0.1", 0)
  STDOUT.flush
end
