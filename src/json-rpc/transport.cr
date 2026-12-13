module JSON
  module RPC
    # Abstract framing/transport layer for sending and receiving JSON-RPC 2.0 payloads.
    abstract class Transport
      # Reads the next complete JSON payload string from the transport.
      # Returns `nil` when the transport has reached a clean EOF or been closed.
      abstract def read_message : String?

      # Writes a complete JSON payload string to the transport.
      # Implementations must be safe to call concurrently from multiple fibers.
      abstract def write_message(payload : String) : Nil

      # Closes the transport. Calling `close` multiple times must be a safe no-op.
      abstract def close : Nil

      # Returns `true` if the transport has been closed.
      abstract def closed? : Bool
    end
  end
end
