# HTTP/2 over TLS

This example uses the local Kemal checkout and the experimental
[`http2` shard](https://github.com/kemalcr/http2).
The example's `shard.override.yml` points both the example and the adapter
at this checkout. Installing Kemal alone keeps the HTTP/1.1 listener.

See the [http2 requirements](https://github.com/kemalcr/http2/blob/v0.1.0-alpha.3/README.md#requirements)
for supported Kemal and Crystal versions. Install Shards, OpenSSL, pkg-config
and the libnghttp2 development files. Check that `curl -V` lists `HTTP2`
before running the example.

- Debian or Ubuntu — `sudo apt-get install libnghttp2-dev libssl-dev pkg-config openssl`
- macOS — `brew install libnghttp2 pkg-config openssl@3`

## Run locally

From `examples/http2`, install the dependencies and create a one-day
certificate for the loopback address. Keep the key in the ignored directory.

```sh
shards install
mkdir -p .crystal
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -keyout .crystal/local.key -out .crystal/local.crt
TLS_CERT=.crystal/local.crt TLS_KEY=.crystal/local.key \
  crystal run app.cr -- --bind 127.0.0.1 --port 3443
```

From another terminal in the same directory, try both protocols.

```sh
curl --cacert .crystal/local.crt --http2 https://127.0.0.1:3443/
# Negotiated HTTP/2.0
curl --cacert .crystal/local.crt --http1.1 https://127.0.0.1:3443/
# Negotiated HTTP/1.1
```

Both requests reach the same route. The client and server select a protocol
during the TLS handshake using ALPN. If both commands report HTTP/1.1, check
that `curl -V` lists `HTTP2` and that you connected directly to this listener.

## Use in an application

Add only the `http2` dependency from `shard.yml` to your existing
Kemal app. Leave the local override here. Register routes and middleware
first, then pass a dedicated TLS context to `Kemal::HTTP2.enable` before
`Kemal.run`. Requiring the shard alone leaves the default listener in place.

This alpha supports HTTP/2 over TLS. It excludes cleartext HTTP/2 (h2c),
server push and WebSockets over HTTP/2. Keep WebSocket upgrades on HTTP/1.1.
