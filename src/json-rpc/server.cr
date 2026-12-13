module JSON
  module RPC
    # A strongly-typed JSON-RPC 2.0 server backed by a `Router`.
    #
    # Can process individual JSON payloads via `#handle_json` or run a serving loop
    # over any `Transport` via `#serve`.
    class Server
      getter router : Router

      def initialize(@router : Router = Router.new)
      end

      def initialize(*, expose_internal_errors : Bool)
        @router = Router.new(expose_internal_errors: expose_internal_errors)
      end

      delegate :expose_internal_errors?, :expose_internal_errors=,
        :method?, :notification?, :registered_methods, :registered_notifications,
        :dispatch, :handle_json,
        to: @router

      def on_error(&block : Exception, RawRequest -> Nil) : self
        @router.on_error(&block)
        self
      end

      def handle(contract : Method(P, R), &block : P -> R) : self forall P, R
        @router.handle(contract, &block)
        self
      end

      def method(name : String, params_type : P.class, return_type : R.class, &block : P -> R) : self forall P, R
        @router.method(name, params_type, return_type, &block)
        self
      end

      def method(name : String, *, returns return_type : R.class, &block : -> R) : self forall R
        @router.method(name, returns: return_type, &block)
        self
      end

      def method_raw(name : String, &block : RawRequest -> String) : self
        @router.method_raw(name, &block)
        self
      end

      def on(contract : NotificationSpec(P), &block : P ->) : self forall P
        @router.on(contract, &block)
        self
      end

      def notification(name : String, params_type : P.class, &block : P ->) : self forall P
        @router.notification(name, params_type, &block)
        self
      end

      def notification(name : String, &block : ->) : self
        @router.notification(name, &block)
        self
      end

      # Reads and processes a single message from `transport`.
      # Returns `true` if a message was processed, or `false` if the transport reached EOF.
      def serve_once(transport : Transport) : Bool
        raw = transport.read_message
        return false unless raw

        if response_json = @router.handle_json(raw)
          transport.write_message(response_json)
        end
        true
      end

      # Continuously reads and dispatches JSON-RPC messages from `transport` until EOF or close.
      def serve(transport : Transport) : Nil
        while serve_once(transport)
        end
      ensure
        transport.close
      end
    end
  end
end
