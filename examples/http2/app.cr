require "kemal"
require "http2"

get "/" do |env|
  "Negotiated #{env.request.version}\n"
end

cert = ENV.fetch("TLS_CERT") { abort "Set TLS_CERT to the certificate file path (see README.md)" }
key = ENV.fetch("TLS_KEY") { abort "Set TLS_KEY to the private key file path (see README.md)" }

tls = OpenSSL::SSL::Context::Server.new
tls.certificate_chain = cert
tls.private_key = key

Kemal::HTTP2.enable(tls)
Kemal.run
