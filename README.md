# json-rpc

A strongly-typed, zero-dependency [JSON-RPC 2.0](https://www.jsonrpc.org/specification) shard for Crystal.

## Features

- **Compile-time typed contracts** (`JSON::RPC::Method(P, R)` and `JSON::RPC::NotificationSpec(P)`) shared between clients and servers
- **Ad-hoc typed methods & calls** without pre-declaring contracts
- **Full JSON-RPC 2.0 compliance**: requests, notifications, `id: null` vs omitted `id`, `result: null`, positional & named params, standard error codes, and typed batching (`BatchPromise(R)`)
- **Zero double-parsing**: raw `params` / `result` slices are captured with `JSON::PullParser#read_raw` and deserialized directly into target Crystal types
- **Multiple built-in transports**:
  - `JSON::RPC::Transports::Line` — newline-delimited JSON (NDJSON) over stdio, sockets, or any `IO`
  - `JSON::RPC::Transports::ContentLength` — `Content-Length` framing (LSP / DAP style) over any `IO`
  - `JSON::RPC::Transports::Memory` — in-memory full-duplex channel pair for testing and in-process RPC
  - `JSON::RPC::HTTPHandler` & `JSON::RPC::HTTPClient` — JSON-RPC 2.0 over HTTP POST
- **Bidirectional peers** (`JSON::RPC::Connection`) with concurrent fiber-safe request correlation, callbacks without deadlocking, timeouts, and clean disconnect propagation

## Installation

Add the dependency to your `shard.yml`:

```yaml
dependencies:
  json-rpc:
    github: Qard/json-rpc
```

Then run `shards install`.

## Usage

### 1. Define shared typed contracts

```crystal
require "json-rpc"

struct AddParams
  include JSON::Serializable

  getter a : Int64
  getter b : Int64

  def initialize(@a, @b); end
end

struct LogParams
  include JSON::Serializable

  getter level : String
  getter message : String

  def initialize(@level, @message); end
end

ADD  = JSON::RPC::Method(AddParams, Int64).new("math.add")
PING = JSON::RPC::Method(Nil, String).new("ping")
LOG  = JSON::RPC::NotificationSpec(LogParams).new("log.emit")
```

### 2. Server & Client over any Transport

```crystal
client_transport, server_transport = JSON::RPC::Transports::Memory.pair

server = JSON::RPC::Server.new
server.handle(ADD) { |params| params.a + params.b }
server.handle(PING) { "pong" }
server.on(LOG) { |params| puts "[#{params.level}] #{params.message}" }

spawn { server.serve(server_transport) }

client = JSON::RPC::Client.new(client_transport)

sum = client.call(ADD, AddParams.new(20, 22)) # => 42_i64 (Int64)
pong = client.call(PING)                      # => "pong" (String)
client.notify(LOG, LogParams.new("info", "hello"))

# Typed batching
r1, r2 = client.batch do |b|
  {
    b.call(ADD, AddParams.new(1, 2)),
    b.call(PING),
  }
end
r1.value # => 3_i64
r2.value # => "pong"

client.close
```

### 3. Bidirectional Peer Connections (LSP / MCP / ACP)

```crystal
a_transport, b_transport = JSON::RPC::Transports::Memory.pair

peer_a = JSON::RPC::Connection.new(a_transport)
peer_b = JSON::RPC::Connection.new(b_transport)

peer_a.method("client.double", NamedTuple(n: Int64), Int64) { |p| p[:n] * 2 }
peer_b.method("server.compute", NamedTuple(n: Int64), Int64) do |p|
  peer_b.call("client.double", {n: p[:n]}, as: Int64) + 1
end

peer_a.start
peer_b.start

peer_a.call("server.compute", {n: 20_i64}, as: Int64) # => 41_i64
```

### 4. HTTP Server & Client

```crystal
rpc_handler = JSON::RPC::HTTPHandler.new(server, path: "/rpc")
http_server = HTTP::Server.new([rpc_handler])
http_server.bind_tcp("127.0.0.1", 8080)
spawn { http_server.listen }

http_client = JSON::RPC::HTTPClient.new("http://127.0.0.1:8080/rpc")
http_client.call(ADD, AddParams.new(2, 3)) # => 5_i64
```

## Development

```bash
crystal spec
crystal tool format --check
ameba
```

## License

MIT — see [LICENSE](LICENSE).
