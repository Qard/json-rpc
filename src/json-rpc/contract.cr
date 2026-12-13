module JSON
  module RPC
    # Compile-time typed contract for a JSON-RPC 2.0 request/response method.
    #
    # Share `Method(P, R)` constants between client and server to enforce matching
    # method names, parameter types, and return types at compile time.
    #
    # ```
    # struct AddParams
    #   include JSON::Serializable
    #   getter a : Int64
    #   getter b : Int64
    #
    #   def initialize(@a, @b); end
    # end
    #
    # ADD = JSON::RPC::Method(AddParams, Int64).new("math.add")
    # ```
    struct Method(P, R)
      getter name : String

      def initialize(@name : String)
      end

      def params_type : P.class
        P
      end

      def result_type : R.class
        R
      end

      # Builds a typed `Request(P)` for this method.
      def build_request(id : ID, params : P) : Request(P)
        Request(P).new(id: id, method: @name, params: params)
      end

      # Builds a parameter-less `Request(Nil)` when `P` is `Nil`.
      def build_request(id : ID) : Request(Nil)
        {% unless P == Nil %}
          {% raise "Method #{P} requires params; pass params to build_request(id, params)" %}
        {% end %}
        Request(Nil).new(id: id, method: @name, params: nil)
      end
    end

    # Compile-time typed contract for a JSON-RPC 2.0 notification (no response expected).
    #
    # ```
    # struct LogParams
    #   include JSON::Serializable
    #   getter level : String
    #   getter message : String
    #
    #   def initialize(@level, @message); end
    # end
    #
    # LOG = JSON::RPC::NotificationSpec(LogParams).new("log.emit")
    # ```
    struct NotificationSpec(P)
      getter name : String

      def initialize(@name : String)
      end

      def params_type : P.class
        P
      end

      # Builds a typed `Notification(P)` for this notification spec.
      def build(params : P) : Notification(P)
        Notification(P).new(method: @name, params: params)
      end

      # Builds a parameter-less `Notification(Nil)` when `P` is `Nil`.
      def build : Notification(Nil)
        {% unless P == Nil %}
          {% raise "NotificationSpec #{P} requires params; pass params to build(params)" %}
        {% end %}
        Notification(Nil).new(method: @name, params: nil)
      end
    end
  end
end
