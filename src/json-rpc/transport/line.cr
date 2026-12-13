require "mutex"

module JSON
  module RPC
    module Transports
      # Newline-delimited JSON (NDJSON) transport over any `IO` stream (e.g. stdio, sockets, pipes).
      class Line < Transport
        @input : IO
        @output : IO
        @close_io : Bool
        @closed = Atomic(Bool).new(false)
        @write_mutex = Mutex.new

        def initialize(@input : IO, @output : IO, @close_io : Bool = false)
        end

        def initialize(io : IO, @close_io : Bool = false)
          @input = io
          @output = io
        end

        # Creates a newline-delimited transport attached to `STDIN` and `STDOUT`.
        def self.stdio : self
          new(STDIN, STDOUT, close_io: false)
        end

        def read_message : String?
          return nil if closed?

          loop do
            line = @input.gets
            return nil if line.nil?

            stripped = line.strip
            return stripped unless stripped.empty?
          end
        rescue IO::Error
          close
          nil
        end

        def write_message(payload : String) : Nil
          raise TransportError.new("Transport is closed") if closed?

          @write_mutex.synchronize do
            raise TransportError.new("Transport is closed") if closed?
            @output << payload << '\n'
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
