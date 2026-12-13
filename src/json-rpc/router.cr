require "json"

module JSON
  module RPC
    # Strongly-typed JSON-RPC 2.0 method and notification router.
    #
    # Used by both `Server` (request/response server) and `Connection` (bidirectional peer).
    class Router
      alias MethodHandler = Proc(RawRequest, String)
      alias NotificationHandler = Proc(RawRequest, Nil)
      alias ErrorCallback = Proc(Exception, RawRequest, Nil)

      # When `true`, unexpected exception messages are included in `-32603` Internal Error responses.
      # Defaults to `false` to avoid leaking internal details to clients.
      property? expose_internal_errors : Bool

      @methods = Hash(String, MethodHandler).new
      @notifications = Hash(String, NotificationHandler).new
      @on_error : ErrorCallback? = nil

      def initialize(@expose_internal_errors : Bool = false)
      end

      # Registers a callback invoked when a handler raises an unexpected (non-`JSON::RPC::Error`) exception.
      def on_error(&block : Exception, RawRequest -> Nil) : self
        @on_error = block
        self
      end

      # Registers a typed handler for a shared `Method(P, R)` contract.
      def handle(contract : Method(P, R), &block : P -> R) : self forall P, R
        method(contract.name, P, R, &block)
      end

      # Registers a typed method handler with explicit parameter and return types.
      def method(name : String, params_type : P.class, return_type : R.class, &block : P -> R) : self forall P, R
        @methods[name] = ->(req : RawRequest) : String do
          params = req.parse_params(P)
          result = block.call(params)
          result.as(R).to_json
        end
        self
      end

      # Registers a parameter-less typed method handler with an explicit return type.
      def method(name : String, *, returns return_type : R.class, &block : -> R) : self forall R
        @methods[name] = ->(req : RawRequest) : String do
          req.parse_params(Nil)
          result = block.call
          result.as(R).to_json
        end
        self
      end

      # Registers a raw method handler that receives `RawRequest` and returns a raw JSON result string.
      def method_raw(name : String, &block : RawRequest -> String) : self
        @methods[name] = block
        self
      end

      # Registers a typed handler for a shared `NotificationSpec(P)` contract.
      def on(contract : NotificationSpec(P), &block : P ->) : self forall P
        notification(contract.name, P) do |params|
          block.call(params)
          nil
        end
      end

      # Registers a typed notification handler with an explicit parameter type.
      def notification(name : String, params_type : P.class, &block : P ->) : self forall P
        @notifications[name] = ->(req : RawRequest) do
          params = req.parse_params(P)
          block.call(params)
          nil
        end
        self
      end

      # Registers a parameter-less notification handler.
      def notification(name : String, &block : ->) : self
        @notifications[name] = ->(req : RawRequest) do
          req.parse_params(Nil)
          block.call
          nil
        end
        self
      end

      # Returns `true` if a method handler is registered under `name`.
      def method?(name : String) : Bool
        @methods.has_key?(name)
      end

      # Returns `true` if a notification handler is registered under `name`.
      def notification?(name : String) : Bool
        @notifications.has_key?(name)
      end

      # Returns all registered method names.
      def registered_methods : Array(String)
        @methods.keys
      end

      # Returns all registered notification names.
      def registered_notifications : Array(String)
        @notifications.keys
      end

      # Dispatches a single parsed `RawRequest`.
      # Returns `nil` if `request` is a notification, or a `RawResponse` if it is a request.
      def dispatch(request : RawRequest) : RawResponse?
        if request.notification?
          dispatch_notification(request)
          return nil
        end

        handler = @methods[request.method]?
        unless handler
          return RawResponse.err(request.id, ErrorObject.method_not_found(request.method))
        end

        begin
          result_json = handler.call(request)
          RawResponse.new(id: request.id, result_json: result_json)
        rescue ex : Error
          RawResponse.err(request.id, ex.to_error_object)
        rescue ex : Exception
          @on_error.try(&.call(ex, request))
          msg = @expose_internal_errors ? (ex.message || "Internal error") : "Internal error"
          RawResponse.err(request.id, ErrorObject.internal_error(msg))
        end
      end

      # Handles a raw JSON-RPC 2.0 payload string (single request, notification, or batch).
      # Returns the JSON response string, or `nil` when no response should be sent
      # (e.g. a notification or a batch consisting solely of notifications).
      def handle_json(input : String) : String?
        payload = begin
          Parser.parse(input)
        rescue ex : Error
          return RawResponse.err(nil, ex.to_error_object).to_json
        end

        unless payload.batch?
          return handle_item(payload.single).try(&.to_json)
        end

        responses = [] of RawResponse
        payload.items.each do |item|
          if resp = handle_item(item)
            responses << resp
          end
        end

        return nil if responses.empty?
        responses.to_json
      end

      private def handle_item(item : ParsedItem) : RawResponse?
        case item
        when RawRequest
          dispatch(item)
        when ErrorObject
          RawResponse.err(nil, item)
        when RawResponse
          RawResponse.err(nil, ErrorObject.invalid_request("Unexpected response object in request payload"))
        end
      end

      private def dispatch_notification(request : RawRequest) : Nil
        if handler = @notifications[request.method]?
          begin
            handler.call(request)
          rescue ex : Error
            @on_error.try(&.call(ex, request))
          rescue ex : Exception
            @on_error.try(&.call(ex, request))
          end
        elsif method_handler = @methods[request.method]?
          # JSON-RPC 2.0 allows invoking regular methods as notifications; discard any result or error.
          begin
            method_handler.call(request)
          rescue ex : Exception
            @on_error.try(&.call(ex, request))
          end
        end
      end
    end
  end
end
