require "json"

module JSON
  module RPC
    # A typed handle representing the result of an individual request inside a JSON-RPC 2.0 batch.
    class BatchPromise(R)
      @response : RawResponse? = nil

      def resolve(response : RawResponse) : Nil
        @response = response
      end

      def resolved? : Bool
        !@response.nil?
      end

      def success? : Bool
        @response.try(&.success?) || false
      end

      def error? : Bool
        @response.try(&.error?) || false
      end

      def error : ErrorObject?
        @response.try(&.error)
      end

      # Returns the deserialized result `R`, or raises `RemoteError` if the remote call failed
      # or `TransportError` if no response was received for this batch item.
      def value : R
        resp = @response
        raise TransportError.new("Batch request did not receive a response") unless resp
        resp.result_as(R)
      end
    end

    # Builder for composing strongly-typed JSON-RPC 2.0 batch payloads.
    class BatchBuilder
      @next_id : Proc(Int64)
      @payloads = [] of String
      @resolvers = Hash(ID, Proc(RawResponse, Nil)).new

      def initialize(@next_id : Proc(Int64))
      end

      # Queues a typed request using a shared `Method(P, R)` contract.
      def call(contract : Method(P, R), params : P) : BatchPromise(R) forall P, R
        id = @next_id.call
        @payloads << contract.build_request(id, params).to_json
        register_promise(id, R)
      end

      # Queues a parameter-less typed request using a shared `Method(Nil, R)` contract.
      def call(contract : Method(Nil, R)) : BatchPromise(R) forall R
        id = @next_id.call
        @payloads << contract.build_request(id).to_json
        register_promise(id, R)
      end

      # Queues an ad-hoc typed request with parameters.
      def call(method : String, params, *, as return_type : R.class) : BatchPromise(R) forall R
        id = @next_id.call
        @payloads << Request.new(id: id, method: method, params: params).to_json
        register_promise(id, R)
      end

      # Queues an ad-hoc parameter-less typed request.
      def call(method : String, *, as return_type : R.class) : BatchPromise(R) forall R
        id = @next_id.call
        @payloads << Request(Nil).new(id: id, method: method, params: nil).to_json
        register_promise(id, R)
      end

      # Queues a typed notification using a shared `NotificationSpec(P)` contract.
      def notify(contract : NotificationSpec(P), params : P) : Nil forall P
        @payloads << contract.build(params).to_json
      end

      # Queues a parameter-less typed notification using a shared `NotificationSpec(Nil)` contract.
      def notify(contract : NotificationSpec(Nil)) : Nil
        @payloads << contract.build.to_json
      end

      # Queues an ad-hoc notification.
      def notify(method : String, params = nil) : Nil
        @payloads << Notification.new(method: method, params: params).to_json
      end

      def empty? : Bool
        @payloads.empty?
      end

      def has_requests? : Bool
        !@resolvers.empty?
      end

      def request_ids : Array(ID)
        @resolvers.keys
      end

      def to_json_array : String
        String.build do |io|
          io << '['
          @payloads.each_with_index do |payload, idx|
            io << ',' if idx > 0
            io << payload
          end
          io << ']'
        end
      end

      def resolve(response : RawResponse) : Nil
        if resolver = @resolvers[response.id]?
          resolver.call(response)
        end
      end

      private def register_promise(id : ID, type : R.class) : BatchPromise(R) forall R
        promise = BatchPromise(R).new
        @resolvers[id] = ->(resp : RawResponse) { promise.resolve(resp) }
        promise
      end
    end
  end
end
