require "mutex"

module JSON
  module RPC
    module Transports
      # `Content-Length` framed transport (LSP / DAP style) over any `IO` stream.
      #
      # Messages are framed with HTTP-like headers:
      # ```text
      # Content-Length: 42\r\n
      # \r\n
      # {"jsonrpc":"2.0","method":"ping","id":1}
      # ```
      class ContentLength < Transport
        DEFAULT_MAX_MESSAGE_SIZE = 16 * 1024 * 1024 # 16 MiB

        @input : IO
        @output : IO
        @close_io : Bool
        @max_message_size : Int32
        @closed = Atomic(Bool).new(false)
        @write_mutex = Mutex.new

        def initialize(
          @input : IO,
          @output : IO,
          @close_io : Bool = false,
          @max_message_size : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
        )
        end

        def initialize(
          io : IO,
          @close_io : Bool = false,
          @max_message_size : Int32 = DEFAULT_MAX_MESSAGE_SIZE,
        )
          @input = io
          @output = io
        end

        # Creates a Content-Length framed transport attached to `STDIN` and `STDOUT`.
        def self.stdio(max_message_size : Int32 = DEFAULT_MAX_MESSAGE_SIZE) : self
          new(STDIN, STDOUT, close_io: false, max_message_size: max_message_size)
        end

        def read_message : String?
          return nil if closed?

          content_length : Int32? = nil
          saw_any_header = false

          loop do
            line = @input.gets('\n')
            if line.nil?
              return nil unless saw_any_header
              raise TransportError.new("Unexpected EOF while reading Content-Length headers")
            end

            trimmed = line.chomp("\n").chomp("\r")
            if trimmed.empty?
              break if saw_any_header
              next
            end

            saw_any_header = true
            colon = trimmed.index(':')
            raise TransportError.new("Malformed header line: #{trimmed.inspect}") unless colon

            name = trimmed[0...colon].strip.downcase
            value = trimmed[(colon + 1)..].strip

            if name == "content-length"
              parsed = value.to_i?
              raise TransportError.new("Invalid Content-Length header: #{value.inspect}") unless parsed && parsed >= 0
              content_length = parsed
            end
          end

          length = content_length
          raise TransportError.new("Missing Content-Length header") unless length

          if length > @max_message_size
            raise TransportError.new("Message size #{length} exceeds maximum allowed size #{@max_message_size}")
          end

          buffer = Bytes.new(length)
          @input.read_fully(buffer)
          String.new(buffer)
        rescue ex : IO::EOFError
          close
          raise TransportError.new("Unexpected EOF while reading message body", cause: ex)
        rescue ex : IO::Error
          close
          nil
        end

        def write_message(payload : String) : Nil
          raise TransportError.new("Transport is closed") if closed?

          @write_mutex.synchronize do
            raise TransportError.new("Transport is closed") if closed?
            @output << "Content-Length: " << payload.bytesize << "\r\n\r\n" << payload
            @output.flush
          end
        rescue ex : IO::Error
          close
          raise TransportError.new("Failed to write message: #{ex.message}", cause: ex)
        end

        def close : Nil
          return unless @closed.swap(true) == false

          if @close_io
            @input.close unless @input.closed?
            @output.close unless @output.closed? || @output.same?(@input)
          end
        rescue IO::Error
          # Ignore errors on close
        end

        def closed? : Bool
          @closed.get
        end
      end
    end
  end
end
