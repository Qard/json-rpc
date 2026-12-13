require "json"

module JSON
  module RPC
    # Standard JSON-RPC 2.0 error codes.
    module ErrorCode
      # Invalid JSON was received by the server.
      PARSE_ERROR = -32700

      # The JSON sent is not a valid Request object.
      INVALID_REQUEST = -32600

      # The method does not exist / is not available.
      METHOD_NOT_FOUND = -32601

      # Invalid method parameter(s).
      INVALID_PARAMS = -32602

      # Internal JSON-RPC error.
      INTERNAL_ERROR = -32603

      # Start of reserved implementation-defined server-error range (inclusive).
      SERVER_ERROR_START = -32099

      # End of reserved implementation-defined server-error range (inclusive).
      SERVER_ERROR_END = -32000
    end

    # Wire representation of a JSON-RPC 2.0 error object.
    struct ErrorObject
      include JSON::Serializable

      # A number indicating the error type that occurred.
      getter code : Int32

      # A short description of the error.
      getter message : String

      # Additional primitive or structured information about the error.
      @[JSON::Field(emit_null: false)]
      getter data : JSON::Any?

      def initialize(@code : Int32, @message : String, @data : JSON::Any? = nil)
      end

      def self.parse_error(message : String = "Parse error", data : JSON::Any? = nil) : self
        new(ErrorCode::PARSE_ERROR, message, data)
      end

      def self.invalid_request(message : String = "Invalid Request", data : JSON::Any? = nil) : self
        new(ErrorCode::INVALID_REQUEST, message, data)
      end

      def self.method_not_found(method : String? = nil, data : JSON::Any? = nil) : self
        msg = method ? "Method not found: #{method}" : "Method not found"
        new(ErrorCode::METHOD_NOT_FOUND, msg, data)
      end

      def self.invalid_params(message : String = "Invalid params", data : JSON::Any? = nil) : self
        new(ErrorCode::INVALID_PARAMS, message, data)
      end

      def self.internal_error(message : String = "Internal error", data : JSON::Any? = nil) : self
        new(ErrorCode::INTERNAL_ERROR, message, data)
      end

      def self.server_error(code : Int32, message : String, data : JSON::Any? = nil) : self
        new(code, message, data)
      end

      # Converts this error object into a `RemoteError` exception.
      def to_exception : RemoteError
        RemoteError.new(code, message, data)
      end

      # Deserializes `data` into a strongly-typed `T`, or returns `nil` if `data` is absent.
      def data_as(type : T.class) : T? forall T
        if raw = @data
          T.from_json(raw.to_json)
        end
      end
    end

    # Base exception for JSON-RPC 2.0 protocol and application errors.
    # Raising any `JSON::RPC::Error` inside a server handler automatically
    # translates into the corresponding JSON-RPC error response.
    class Error < Exception
      getter code : Int32
      getter data : JSON::Any?

      def initialize(@code : Int32, message : String, @data : JSON::Any? = nil, cause : Exception? = nil)
        super(message, cause)
      end

      def to_error_object : ErrorObject
        ErrorObject.new(@code, message || "Error", @data)
      end

      # Deserializes `data` into a strongly-typed `T`, or returns `nil` if `data` is absent.
      def data_as(type : T.class) : T? forall T
        if raw = @data
          T.from_json(raw.to_json)
        end
      end
    end

    # Raised when invalid JSON is received (-32700).
    class ParseError < Error
      def initialize(message : String = "Parse error", data : JSON::Any? = nil, cause : Exception? = nil)
        super(ErrorCode::PARSE_ERROR, message, data, cause)
      end
    end

    # Raised when a JSON value is not a valid JSON-RPC 2.0 Request (-32600).
    class InvalidRequestError < Error
      def initialize(message : String = "Invalid Request", data : JSON::Any? = nil, cause : Exception? = nil)
        super(ErrorCode::INVALID_REQUEST, message, data, cause)
      end
    end

    # Raised when a requested method does not exist (-32601).
    class MethodNotFoundError < Error
      def initialize(method : String? = nil, data : JSON::Any? = nil, cause : Exception? = nil)
        msg = method ? "Method not found: #{method}" : "Method not found"
        super(ErrorCode::METHOD_NOT_FOUND, msg, data, cause)
      end
    end

    # Raised when method parameters fail validation or deserialization (-32602).
    class InvalidParamsError < Error
      def initialize(message : String = "Invalid params", data : JSON::Any? = nil, cause : Exception? = nil)
        super(ErrorCode::INVALID_PARAMS, message, data, cause)
      end
    end

    # Raised on an internal JSON-RPC error (-32603).
    class InternalError < Error
      def initialize(message : String = "Internal error", data : JSON::Any? = nil, cause : Exception? = nil)
        super(ErrorCode::INTERNAL_ERROR, message, data, cause)
      end
    end

    # Raised on the client when the remote peer returns a JSON-RPC error response.
    class RemoteError < Error
    end

    # Raised when an underlying transport fails (closed stream, framing error, HTTP error, etc.).
    class TransportError < Exception
    end

    # Raised when a client request exceeds its configured timeout.
    class TimeoutError < TransportError
    end
  end
end
