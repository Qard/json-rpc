require "../spec_helper"

describe JSON::RPC::Transports do
  describe JSON::RPC::Transports::Line do
    it "reads and writes newline-delimited JSON and skips blank lines" do
      buf = IO::Memory.new
      writer = JSON::RPC::Transports::Line.new(IO::Memory.new, buf)
      writer.write_message(%({"jsonrpc":"2.0","method":"ping","id":1}))
      buf << "\n   \n"
      writer.write_message(%({"jsonrpc":"2.0","method":"ping","id":2}))

      buf.rewind
      reader = JSON::RPC::Transports::Line.new(buf, IO::Memory.new)
      reader.read_message.should eq(%({"jsonrpc":"2.0","method":"ping","id":1}))
      reader.read_message.should eq(%({"jsonrpc":"2.0","method":"ping","id":2}))
      reader.read_message.should be_nil
    end
  end

  describe JSON::RPC::Transports::ContentLength do
    it "frames and parses UTF-8 messages with Content-Length headers" do
      buf = IO::Memory.new
      payload1 = %({"jsonrpc":"2.0","method":"greet","params":{"text":"héllo 🚀"},"id":1})
      payload2 = %({"jsonrpc":"2.0","method":"ping","id":2})

      writer = JSON::RPC::Transports::ContentLength.new(IO::Memory.new, buf)
      writer.write_message(payload1)
      writer.write_message(payload2)

      buf.rewind
      reader = JSON::RPC::Transports::ContentLength.new(buf, IO::Memory.new)
      reader.read_message.should eq(payload1)
      reader.read_message.should eq(payload2)
      reader.read_message.should be_nil
    end

    it "supports case-insensitive headers and additional headers like Content-Type" do
      body = %({"jsonrpc":"2.0","method":"ping","id":1})
      raw = "Content-Type: application/vscode-jsonrpc; charset=utf-8\r\ncontent-length: #{body.bytesize}\r\n\r\n#{body}"
      reader = JSON::RPC::Transports::ContentLength.new(IO::Memory.new(raw), IO::Memory.new)
      reader.read_message.should eq(body)
    end

    it "rejects messages exceeding max_message_size" do
      body = %({"jsonrpc":"2.0","method":"ping","id":1})
      raw = "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
      reader = JSON::RPC::Transports::ContentLength.new(IO::Memory.new(raw), IO::Memory.new, max_message_size: 10)
      expect_raises(JSON::RPC::TransportError, /exceeds maximum/) do
        reader.read_message
      end
    end
  end

  describe JSON::RPC::Transports::Memory do
    it "exchanges messages bidirectionally and propagates close as EOF" do
      a, b = JSON::RPC::Transports::Memory.pair
      a.write_message("hello")
      b.read_message.should eq("hello")

      b.write_message("world")
      a.read_message.should eq("world")

      a.close
      b.read_message.should be_nil
    end
  end
end
