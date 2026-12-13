require "http/client"
require "http/server"
require "uri"

module JSON
  module RPC
    # An `HTTP::Handler` that exposes a `JSON::RPC::Router` or `JSON::RPC::Server`
    # over HTTP POST.
    #
    # - Accepts `POST` requests (optionally filtered to a specific `path`).
    # - Returns `200 OK` with `application/json` when a JSON-RPC response is produced.
    # - Returns `204 No Content` for notifications (or notification-only batches).
    # - Returns `405 Method Not Allowed` for non-POST requests matching `path`.
    class HTTPHandler
      include HTTP::Handler

      getter router : Router
      getter path : String?

      def initialize(@router : Router, @path : String? = nil)
      end

      def initialize(server : Server, @path : String? = nil)
        @router = server.router
      end

      def call(context : HTTP::Server::Context) : Nil
        if expected_path = @path
          unless context.request.path == expected_path
            call_next(context)
            return
          end
        end

        unless context.request.method == "POST"
          context.response.status = HTTP::Status::METHOD_NOT_ALLOWED
          context.response.headers["Allow"] = "POST"
          return
        end

        body = context.request.body.try(&.gets_to_end) || ""
        if response_json = @router.handle_json(body)
          context.response.status = HTTP::Status::OK
          context.response.content_type = "application/json"
          context.response.print(response_json)
        else
          context.response.status = HTTP::Status::NO_CONTENT
        end
      end
    end

    # A strongly-typed JSON-RPC 2.0 client over HTTP POST.
    class HTTPClient
      getter uri : URI
      getter headers : HTTP::Headers
      property timeout : Time::Span?

      @next_id = Atomic(Int64).new(0_i64)

      def initialize(
        uri : String | URI,
        headers : HTTP::Headers = HTTP::Headers.new,
        @timeout : Time::Span? = nil,
      )
        @uri = uri.is_a?(URI) ? uri : URI.parse(uri)
        @headers = headers.dup
        @headers["Content-Type"] ||= "application/json"
        @headers["Accept"] ||= "application/json"
      end

      # Invokes a typed `Method(P, R)` contract over HTTP POST.
      def call(contract : Method(P, R), params : P) : R forall P, R
        id = next_id
        payload = contract.build_request(id, params).to_json
        post_single(payload, id).result_as(R)
      end

      # Invokes a parameter-less typed `Method(Nil, R)` contract over HTTP POST.
      def call(contract : Method(Nil, R)) : R forall R
        id = next_id
        payload = contract.build_request(id).to_json
        post_single(payload, id).result_as(R)
      end

      # Invokes an ad-hoc typed method with parameters over HTTP POST.
      def call(method : String, params, *, as return_type : R.class) : R forall R
        id = next_id
        payload = Request.new(id: id, method: method, params: params).to_json
        post_single(payload, id).result_as(R)
      end

      # Invokes an ad-hoc parameter-less typed method over HTTP POST.
      def call(method : String, *, as return_type : R.class) : R forall R
        id = next_id
        payload = Request(Nil).new(id: id, method: method, params: nil).to_json
        post_single(payload, id).result_as(R)
      end

      # Sends a typed notification over HTTP POST.
      def notify(contract : NotificationSpec(P), params : P) : Nil forall P
        post_raw(contract.build(params).to_json)
      end

      # Sends a parameter-less typed notification over HTTP POST.
      def notify(contract : NotificationSpec(Nil)) : Nil
        post_raw(contract.build.to_json)
      end

      # Sends an ad-hoc notification over HTTP POST.
      def notify(method : String, params = nil) : Nil
        post_raw(Notification.new(method: method, params: params).to_json)
      end

      # Executes a strongly-typed JSON-RPC 2.0 batch over a single HTTP POST.
      def batch(&)
        builder = BatchBuilder.new(-> { next_id })
        result = yield builder
        return result if builder.empty?

        response = post_raw(builder.to_json_array)
        return result unless builder.has_requests?

        body = response.body
        raise TransportError.new("Empty response body for batch request") if body.empty?

        parsed = Parser.parse(body)
        parsed.items.each do |item|
          if item.is_a?(RawResponse)
            builder.resolve(item)
          end
        end

        result
      end

      private def next_id : Int64
        @next_id.add(1_i64) + 1_i64
      end

      private def post_single(payload : String, expected_id : ID) : RawResponse
        response = post_raw(payload)
        body = response.body
        raise TransportError.new("Empty HTTP response body for request id=#{expected_id.inspect}") if body.empty?

        parsed = Parser.parse(body)
        if parsed.batch?
          raise TransportError.new("Expected single JSON-RPC response, got batch")
        end

        item = parsed.single
        case item
        when RawResponse
          item
        when ErrorObject
          raise item.to_exception
        else
          raise TransportError.new("Expected JSON-RPC response, got request")
        end
      end

      private def post_raw(payload : String) : HTTP::Client::Response
        HTTP::Client.new(@uri) do |client|
          if t = @timeout
            client.connect_timeout = t
            client.read_timeout = t
            client.write_timeout = t
          end

          path = @uri.request_target
          response = client.post(path, headers: @headers, body: payload)
          unless response.success?
            raise TransportError.new("HTTP #{response.status_code}: #{response.status_message}")
          end
          response
        end
      rescue ex : IO::Error | Socket::Error
        raise TransportError.new("HTTP transport error: #{ex.message}", cause: ex)
      end
    end
  end
end
