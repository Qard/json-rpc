module JSON
  module RPC
    module Transports
      # In-memory full-duplex channel-based transport, ideal for testing and
      # in-process fiber-to-fiber JSON-RPC communication.
      class Memory < Transport
        @incoming : Channel(String)
        @outgoing : Channel(String)
        @closed = Atomic(Bool).new(false)

        def initialize(@incoming : Channel(String), @outgoing : Channel(String))
        end

        # Creates a connected pair `{a, b}` of in-memory transports.
        # Messages written to `a` are read from `b`, and vice versa.
        def self.pair(capacity : Int32 = 32) : {self, self}
          a_to_b = Channel(String).new(capacity)
          b_to_a = Channel(String).new(capacity)
          {new(b_to_a, a_to_b), new(a_to_b, b_to_a)}
        end

        def read_message : String?
          return nil if closed?
          @incoming.receive?
        end

        def write_message(payload : String) : Nil
          raise TransportError.new("Transport is closed") if closed?
          @outgoing.send(payload)
        rescue Channel::ClosedError
          close
          raise TransportError.new("Peer transport closed")
        end

        def close : Nil
          return unless @closed.swap(true) == false
          @outgoing.close
        end

        def closed? : Bool
          @closed.get
        end
      end
    end
  end
end
