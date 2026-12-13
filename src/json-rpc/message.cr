require "json"

module JSON
  module RPC
    # A strongly-typed JSON-RPC 2.0 Request object.
    struct Request(P)
      getter jsonrpc : String
      getter id : ID
      getter method : String
      getter params : P

      def initialize(@id : ID, @method : String, @params : P = nil, @jsonrpc : String = PROTOCOL_VERSION)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "jsonrpc", @jsonrpc
          json.field "id", @id
          json.field "method", @method
          unless @params.nil?
            json.field "params", @params
          end
        end
      end
    end

    # A strongly-typed JSON-RPC 2.0 Notification object (never includes `"id"`).
    struct Notification(P)
      getter jsonrpc : String
      getter method : String
      getter params : P

      def initialize(@method : String, @params : P = nil, @jsonrpc : String = PROTOCOL_VERSION)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "jsonrpc", @jsonrpc
          json.field "method", @method
          unless @params.nil?
            json.field "params", @params
          end
        end
      end
    end

    # A strongly-typed JSON-RPC 2.0 Response object (either a typed `result` or an `ErrorObject`).
    struct Response(R)
      getter jsonrpc : String
      getter id : ID
      getter error : ErrorObject?

      @result : R?
      @has_result : Bool

      def initialize(*, @id : ID, result : R, @jsonrpc : String = PROTOCOL_VERSION)
        @result = result
        @has_result = true
        @error = nil
      end

      def initialize(*, @id : ID, @error : ErrorObject, @jsonrpc : String = PROTOCOL_VERSION)
        @result = nil
        @has_result = false
      end

      def self.ok(id : ID, result : R) : self
        new(id: id, result: result)
      end

      def self.err(id : ID, error : ErrorObject) : self
        new(id: id, error: error)
      end

      def success? : Bool
        @has_result && @error.nil?
      end

      def error? : Bool
        !@error.nil?
      end

      # Returns the typed result or raises `RemoteError` if this is an error response.
      def unwrap : R
        if err = @error
          raise err.to_exception
        end
        unless @has_result
          raise InternalError.new("Response has neither result nor error")
        end
        @result.as(R)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "jsonrpc", @jsonrpc
          json.field "id", @id
          if err = @error
            json.field "error", err
          else
            json.field "result", @result
          end
        end
      end
    end

    # Wire-level representation of a parsed JSON-RPC 2.0 Request or Notification.
    #
    # Preserves `params_json` as raw JSON so handlers can deserialize directly into
    # their target Crystal types without intermediate `JSON::Any` allocations, and
    # tracks `has_id` explicitly to distinguish notifications (no `"id"` member)
    # from requests with `"id": null`.
    struct RawRequest
      getter jsonrpc : String
      getter method : String
      getter params_json : String?
      getter id : ID
      getter? has_id : Bool

      def initialize(
        @method : String,
        @params_json : String? = nil,
        @id : ID = nil,
        @has_id : Bool = false,
        @jsonrpc : String = PROTOCOL_VERSION,
      )
      end

      def notification? : Bool
        !@has_id
      end

      def request? : Bool
        @has_id
      end

      # Deserializes `params_json` into type `T`.
      # Raises `InvalidParamsError` if deserialization fails or required params are missing.
      def parse_params(type : T.class) : T forall T
        {% if T == Nil %}
          if raw = @params_json
            # Allow empty object/array or null when handler takes no params?
            # Strictly, nil params means absent params; allow omitted params cleanly.
            raise InvalidParamsError.new("Method '#{@method}' does not accept parameters") unless raw == "null"
          end
          nil
        {% else %}
          raw = @params_json
          if raw.nil?
            {% if T.nilable? %}
              return nil
            {% else %}
              raise InvalidParamsError.new("Missing required params for method '#{@method}'")
            {% end %}
          end

          begin
            T.from_json(raw)
          rescue ex : JSON::SerializableError | JSON::ParseException
            raise InvalidParamsError.new("Invalid params for method '#{@method}': #{ex.message}", cause: ex)
          end
        {% end %}
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "jsonrpc", @jsonrpc
          if @has_id
            json.field "id", @id
          end
          json.field "method", @method
          if raw = @params_json
            json.field "params" { json.raw(raw) }
          end
        end
      end
    end

    # Wire-level representation of a JSON-RPC 2.0 Response (success or error).
    struct RawResponse
      getter jsonrpc : String
      getter id : ID
      getter result_json : String?
      getter? has_result : Bool
      getter error : ErrorObject?

      def initialize(
        *,
        @id : ID,
        @result_json : String,
        @jsonrpc : String = PROTOCOL_VERSION,
      )
        @has_result = true
        @error = nil
      end

      def initialize(
        *,
        @id : ID,
        @error : ErrorObject,
        @jsonrpc : String = PROTOCOL_VERSION,
      )
        @result_json = nil
        @has_result = false
      end

      def self.ok(id : ID, result) : self
        new(id: id, result_json: result.to_json)
      end

      def self.err(id : ID, error : ErrorObject) : self
        new(id: id, error: error)
      end

      def success? : Bool
        @has_result && @error.nil?
      end

      def error? : Bool
        !@error.nil?
      end

      # Deserializes `result_json` into type `T`, or raises `RemoteError` if this is an error response.
      def result_as(type : T.class) : T forall T
        if err = @error
          raise err.to_exception
        end

        raw = @result_json
        unless @has_result && raw
          raise InternalError.new("Response missing result field")
        end

        {% if T == Nil %}
          nil
        {% else %}
          begin
            T.from_json(raw)
          rescue ex : JSON::SerializableError | JSON::ParseException
            raise ParseError.new("Failed to deserialize response result as #{T}: #{ex.message}", cause: ex)
          end
        {% end %}
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "jsonrpc", @jsonrpc
          json.field "id", @id
          if err = @error
            json.field "error", err
          elsif raw = @result_json
            json.field "result" { json.raw(raw) }
          else
            json.field "result", nil
          end
        end
      end
    end

    # A single parsed wire message item: either a valid request/notification,
    # a valid response, or an `ErrorObject` (e.g. Invalid Request) for a malformed entry.
    alias ParsedItem = RawRequest | RawResponse | ErrorObject

    # Result of parsing an incoming JSON payload (either a single message or a batch).
    struct ParsedPayload
      getter items : Array(ParsedItem)
      getter? batch : Bool

      def initialize(@items : Array(ParsedItem), @batch : Bool)
      end

      def single : ParsedItem
        @items.first
      end
    end

    # Spec-compliant JSON-RPC 2.0 wire parser.
    module Parser
      extend self

      # Parses a JSON payload string into a `ParsedPayload`.
      # Raises `ParseError` on malformed JSON, or `InvalidRequestError` if the
      # top-level value is not an object or non-empty array.
      def parse(input : String) : ParsedPayload
        pull = JSON::PullParser.new(input)
        case pull.kind
        when .begin_object?
          item = parse_object(pull)
          ensure_eof(pull)
          ParsedPayload.new([item] of ParsedItem, batch: false)
        when .begin_array?
          items = [] of ParsedItem
          pull.read_array do
            if pull.kind.begin_object?
              items << parse_object(pull)
            else
              pull.read_raw
              items << ErrorObject.invalid_request("Batch element must be a JSON object")
            end
          end
          ensure_eof(pull)
          if items.empty?
            raise InvalidRequestError.new("Batch request must not be empty")
          end
          ParsedPayload.new(items, batch: true)
        else
          raise InvalidRequestError.new("JSON-RPC payload must be an object or array")
        end
      rescue ex : JSON::ParseException
        raise ParseError.new("Parse error: #{ex.message}", cause: ex)
      end

      private def ensure_eof(pull : JSON::PullParser) : Nil
        unless pull.kind.eof?
          raise ParseError.new("Unexpected trailing tokens after JSON payload")
        end
      end

      private class ParsedFields
        property jsonrpc : String? = nil
        property method : String? = nil
        property? method_invalid = false
        property params_json : String? = nil
        property? params_invalid = false
        property id : ID = nil
        property? has_id = false
        property? id_invalid = false
        property result_json : String? = nil
        property? has_result = false
        property error_obj : ErrorObject? = nil
        property? has_error = false
        property? error_invalid = false
      end

      private def parse_object(pull : JSON::PullParser) : ParsedItem
        fields = ParsedFields.new
        pull.read_object { |key| read_object_field(pull, key, fields) }
        build_item(fields)
      end

      private def read_object_field(pull : JSON::PullParser, key : String, fields : ParsedFields) : Nil
        case key
        when "jsonrpc"
          fields.jsonrpc = pull.kind.string? ? pull.read_string : (pull.read_raw; "")
        when "method"
          if pull.kind.string?
            fields.method = pull.read_string
          else
            pull.read_raw
            fields.method_invalid = true
          end
        when "params"
          read_params_field(pull, fields)
        when "id"
          read_id_field(pull, fields)
        when "result"
          fields.has_result = true
          fields.result_json = pull.read_raw
        when "error"
          read_error_field(pull, fields)
        else
          pull.read_raw
        end
      end

      private def read_params_field(pull : JSON::PullParser, fields : ParsedFields) : Nil
        if pull.kind.begin_object? || pull.kind.begin_array?
          fields.params_json = pull.read_raw
        else
          pull.read_raw
          fields.params_invalid = true
        end
      end

      private def read_id_field(pull : JSON::PullParser, fields : ParsedFields) : Nil
        fields.has_id = true
        case pull.kind
        when .string?
          fields.id = pull.read_string
        when .int?
          fields.id = pull.read_int
        when .null?
          pull.read_null
          fields.id = nil
        else
          pull.read_raw
          fields.id_invalid = true
        end
      end

      private def read_error_field(pull : JSON::PullParser, fields : ParsedFields) : Nil
        fields.has_error = true
        fields.error_obj = ErrorObject.new(pull)
      rescue JSON::SerializableError | JSON::ParseException
        fields.error_invalid = true
      end

      private def build_item(fields : ParsedFields) : ParsedItem
        if fields.jsonrpc != PROTOCOL_VERSION
          return ErrorObject.invalid_request("Missing or invalid 'jsonrpc' version (expected \"2.0\")")
        end
        return ErrorObject.invalid_request("Invalid 'id': must be a string, integer, or null") if fields.id_invalid?
        return ErrorObject.invalid_request("Invalid 'method': must be a string") if fields.method_invalid?

        if method_name = fields.method
          build_request_item(method_name, fields)
        elsif fields.has_result? || fields.has_error?
          build_response_item(fields)
        else
          ErrorObject.invalid_request("Object is neither a JSON-RPC request nor response")
        end
      end

      private def build_request_item(method_name : String, fields : ParsedFields) : ParsedItem
        if fields.has_result? || fields.has_error?
          return ErrorObject.invalid_request("Message cannot contain both 'method' and 'result'/'error'")
        end
        if fields.params_invalid?
          return ErrorObject.invalid_request("Invalid 'params': must be an array or object")
        end

        RawRequest.new(
          method: method_name,
          params_json: fields.params_json,
          id: fields.id,
          has_id: fields.has_id?,
          jsonrpc: PROTOCOL_VERSION,
        )
      end

      private def build_response_item(fields : ParsedFields) : ParsedItem
        if fields.has_result? && fields.has_error?
          return ErrorObject.invalid_request("Response cannot contain both 'result' and 'error'")
        end
        return ErrorObject.invalid_request("Response must contain 'id'") unless fields.has_id?

        if fields.has_error?
          err = fields.error_obj
          if fields.error_invalid? || err.nil?
            return ErrorObject.invalid_request("Invalid 'error' object in response")
          end
          return RawResponse.new(id: fields.id, error: err)
        end

        RawResponse.new(id: fields.id, result_json: fields.result_json || "null")
      end
    end
  end
end
