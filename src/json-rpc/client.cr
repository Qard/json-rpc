module JSON
  module RPC
    # A strongly-typed JSON-RPC 2.0 client over any streaming `Transport`.
    #
    # Wraps `Connection` with automatic background reading so callers can immediately
    # invoke `#call`, `#notify`, and `#batch` concurrently from any fiber.
    class Client
      getter connection : Connection

      def initialize(transport : Transport, *, default_timeout : Time::Span? = nil)
        @connection = Connection.new(transport, default_timeout: default_timeout, auto_start: true)
      end

      delegate :default_timeout, :default_timeout=, :close, :closed?, :transport, to: @connection

      def call(contract : Method(P, R), params : P, *, timeout : Time::Span? = @connection.default_timeout) : R forall P, R
        @connection.call(contract, params, timeout: timeout)
      end

      def call(contract : Method(Nil, R), *, timeout : Time::Span? = @connection.default_timeout) : R forall R
        @connection.call(contract, timeout: timeout)
      end

      def call(method : String, params, *, as return_type : R.class, timeout : Time::Span? = @connection.default_timeout) : R forall R
        @connection.call(method, params, as: return_type, timeout: timeout)
      end

      def call(method : String, *, as return_type : R.class, timeout : Time::Span? = @connection.default_timeout) : R forall R
        @connection.call(method, as: return_type, timeout: timeout)
      end

      def notify(contract : NotificationSpec(P), params : P) : Nil forall P
        @connection.notify(contract, params)
      end

      def notify(contract : NotificationSpec(Nil)) : Nil
        @connection.notify(contract)
      end

      def notify(method : String, params = nil) : Nil
        @connection.notify(method, params)
      end

      def batch(*, timeout : Time::Span? = @connection.default_timeout, &)
        @connection.batch(timeout: timeout) { |builder| yield builder }
      end
    end
  end
end
