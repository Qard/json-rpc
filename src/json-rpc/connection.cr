require "mutex"

module JSON
  module RPC
    # A full-duplex, concurrent, bidirectional JSON-RPC 2.0 peer connection.
    #
    # Supports simultaneously sending typed requests/notifications/batches and
    # receiving/dispatching incoming requests/notifications over a single `Transport`.
    # Ideal for bidirectional protocols like LSP, MCP, and ACP.
    class Connection
      getter transport : Transport
      getter router : Router
      property default_timeout : Time::Span?

      @next_id = Atomic(Int64).new(0_i64)
      @pending = Hash(ID, Channel(RawResponse)).new
      @pending_mutex = Mutex.new
      @started = Atomic(Bool).new(false)
      @closed = Atomic(Bool).new(false)
      @done = Channel(Nil).new(1)

      def initialize(
        @transport : Transport,
        @router : Router = Router.new,
        @default_timeout : Time::Span? = nil,
        auto_start : Bool = false,
      )
        start if auto_start
      end

      # Delegate router registration helpers for ergonomic bidirectional setup.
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

      def on_error(&block : Exception, RawRequest -> Nil) : self
        @router.on_error(&block)
        self
      end

      # Starts the background read loop in a new fiber.
      # Safe to call multiple times; subsequent calls are no-ops.
      def start : self
        if @started.swap(true) == false
          spawn { read_loop }
        end
        self
      end

      # Runs the read loop in the current fiber until the transport reaches EOF or is closed.
      def run : Nil
        return unless @started.swap(true) == false
        read_loop
      end

      # Waits until the connection's read loop has exited.
      def wait : Nil
        @done.receive?
      end

      # Closes the connection and fails any in-flight requests with `TransportError`.
      def close : Nil
        return unless @closed.swap(true) == false
        @transport.close
        fail_all_pending
      end

      def closed? : Bool
        @closed.get || @transport.closed?
      end

      # Invokes a typed `Method(P, R)` contract with `params` and returns the typed result `R`.
      def call(contract : Method(P, R), params : P, *, timeout : Time::Span? = @default_timeout) : R forall P, R
        id = next_id
        payload = contract.build_request(id, params).to_json
        send_request(id, payload, timeout).result_as(R)
      end

      # Invokes a parameter-less typed `Method(Nil, R)` contract and returns the typed result `R`.
      def call(contract : Method(Nil, R), *, timeout : Time::Span? = @default_timeout) : R forall R
        id = next_id
        payload = contract.build_request(id).to_json
        send_request(id, payload, timeout).result_as(R)
      end

      # Invokes an ad-hoc typed JSON-RPC method with `params` and deserializes the result as `R`.
      def call(method : String, params, *, as return_type : R.class, timeout : Time::Span? = @default_timeout) : R forall R
        id = next_id
        payload = Request.new(id: id, method: method, params: params).to_json
        send_request(id, payload, timeout).result_as(R)
      end

      # Invokes an ad-hoc parameter-less JSON-RPC method and deserializes the result as `R`.
      def call(method : String, *, as return_type : R.class, timeout : Time::Span? = @default_timeout) : R forall R
        id = next_id
        payload = Request(Nil).new(id: id, method: method, params: nil).to_json
        send_request(id, payload, timeout).result_as(R)
      end

      # Sends a typed notification using a shared `NotificationSpec(P)` contract.
      def notify(contract : NotificationSpec(P), params : P) : Nil forall P
        @transport.write_message(contract.build(params).to_json)
      end

      # Sends a parameter-less typed notification using a shared `NotificationSpec(Nil)` contract.
      def notify(contract : NotificationSpec(Nil)) : Nil
        @transport.write_message(contract.build.to_json)
      end

      # Sends an ad-hoc notification.
      def notify(method : String, params = nil) : Nil
        @transport.write_message(Notification.new(method: method, params: params).to_json)
      end

      # Builds and executes a strongly-typed JSON-RPC 2.0 batch.
      #
      # ```
      # r1, r2 = conn.batch do |b|
      #   {b.call(ADD, AddParams.new(1, 2)), b.call(ADD, AddParams.new(3, 4))}
      # end
      # r1.value # => 3_i64
      # r2.value # => 7_i64
      # ```
      def batch(*, timeout : Time::Span? = @default_timeout, &)
        start unless @started.get
        builder = BatchBuilder.new(-> { next_id })
        result = yield builder
        return result if builder.empty?

        ids = builder.request_ids
        channels = Hash(ID, Channel(RawResponse)).new(initial_capacity: ids.size)

        @pending_mutex.synchronize do
          raise TransportError.new("Connection is closed") if closed?
          ids.each do |id|
            ch = Channel(RawResponse).new(1)
            @pending[id] = ch
            channels[id] = ch
          end
        end

        begin
          @transport.write_message(builder.to_json_array)
        rescue ex
          cleanup_pending(ids)
          raise ex
        end

        return result if ids.empty?

        deadline = timeout ? Time.instant + timeout : nil
        channels.each do |id, channel|
          remaining = deadline ? deadline - Time.instant : nil
          if remaining && remaining <= Time::Span.zero
            cleanup_pending(ids)
            raise TimeoutError.new("Batch request timed out waiting for response id=#{id.inspect}")
          end
          resp = receive_with_timeout(channel, remaining, id)
          builder.resolve(resp)
        end

        result
      ensure
        cleanup_pending(ids) if ids
      end

      private def next_id : Int64
        @next_id.add(1_i64) + 1_i64
      end

      private def send_request(id : ID, payload : String, timeout : Time::Span?) : RawResponse
        start unless @started.get

        ch = Channel(RawResponse).new(1)
        @pending_mutex.synchronize do
          raise TransportError.new("Connection is closed") if closed?
          @pending[id] = ch
        end

        begin
          @transport.write_message(payload)
        rescue ex
          remove_pending(id)
          raise ex
        end

        begin
          receive_with_timeout(ch, timeout, id)
        ensure
          remove_pending(id)
        end
      end

      private def receive_with_timeout(ch : Channel(RawResponse), timeout : Time::Span?, id : ID) : RawResponse
        if timeout
          select
          when resp = ch.receive?
            raise TransportError.new("Connection closed while waiting for response id=#{id.inspect}") unless resp
            resp
          when timeout(timeout)
            raise TimeoutError.new("JSON-RPC request id=#{id.inspect} timed out after #{timeout}")
          end
        else
          resp = ch.receive?
          raise TransportError.new("Connection closed while waiting for response id=#{id.inspect}") unless resp
          resp
        end
      end

      private def remove_pending(id : ID) : Nil
        @pending_mutex.synchronize do
          @pending.delete(id)
        end
      end

      private def cleanup_pending(ids : Array(ID)) : Nil
        @pending_mutex.synchronize do
          ids.each { |id| @pending.delete(id) }
        end
      end

      private def fail_all_pending : Nil
        channels = @pending_mutex.synchronize do
          vals = @pending.values
          @pending.clear
          vals
        end
        channels.each(&.close)
      end

      private def read_loop : Nil
        while raw = @transport.read_message
          handle_incoming(raw)
        end
      ensure
        @closed.set(true)
        fail_all_pending
        @done.close
      end

      private def handle_incoming(raw : String) : Nil
        payload = begin
          Parser.parse(raw)
        rescue ex : Error
          safe_write(RawResponse.err(nil, ex.to_error_object).to_json)
          return
        end

        if payload.batch?
          handle_incoming_batch(payload.items)
        else
          handle_incoming_single(payload.single)
        end
      end

      private def handle_incoming_single(item : ParsedItem) : Nil
        case item
        when RawResponse
          deliver_response(item)
        when RawRequest
          if item.notification?
            # Dispatch notifications synchronously in arrival order so causal
            # ordering is preserved relative to subsequent responses (e.g. ACP/LSP streaming).
            @router.dispatch(item)
          else
            spawn do
              if resp = @router.dispatch(item)
                safe_write(resp.to_json)
              end
            end
          end
        when ErrorObject
          safe_write(RawResponse.err(nil, item).to_json)
        end
      end

      private def handle_incoming_batch(items : Array(ParsedItem)) : Nil
        # If the batch contains responses, deliver them to pending callers;
        # if it contains requests/errors, dispatch them and reply with a batch response.
        request_items = [] of ParsedItem

        items.each do |item|
          case item
          when RawResponse
            deliver_response(item)
          else
            request_items << item
          end
        end

        return if request_items.empty?

        spawn do
          responses = [] of RawResponse
          request_items.each do |item|
            case item
            when RawRequest
              if resp = @router.dispatch(item)
                responses << resp
              end
            when ErrorObject
              responses << RawResponse.err(nil, item)
            end
          end
          unless responses.empty?
            safe_write(responses.to_json)
          end
        end
      end

      private def deliver_response(resp : RawResponse) : Nil
        ch = @pending_mutex.synchronize { @pending.delete(resp.id) }
        return unless ch

        begin
          ch.send(resp)
        rescue Channel::ClosedError
          # Caller already timed out or closed
        end
      end

      private def safe_write(payload : String) : Nil
        return if closed?
        @transport.write_message(payload)
      rescue TransportError
        close
      end
    end
  end
end
