module JSON
  module RPC
    VERSION = "0.1.0"

    # The JSON-RPC protocol version string mandated by the 2.0 specification.
    PROTOCOL_VERSION = "2.0"

    # Valid JSON-RPC 2.0 request/response identifier types.
    alias ID = String | Int64 | Nil
  end
end
