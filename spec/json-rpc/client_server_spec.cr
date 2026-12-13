require "../spec_helper"

describe "Client, Server, and Bidirectional Connection" do
  it "executes typed calls, notifications, and batches over Memory transport" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    logs = Channel(LogParams).new(4)

    server = JSON::RPC::Server.new
    server.handle(TestContracts::ADD) { |params| params.a + params.b }
    server.handle(TestContracts::SUB_TUP) { |tuple| tuple[0] - tuple[1] }
    server.handle(TestContracts::PING) { "pong" }
    server.handle(TestContracts::GET_USER) { |params| params[:id] == 7 ? User.new(7, "Bond") : nil }
    server.on(TestContracts::LOG) { |params| logs.send(params) }
    server.method("fail.typed", returns: Nil) do
      raise JSON::RPC::Error.new(-32005, "Custom error", JSON.parse(ErrorDetail.new("id", "bad").to_json))
    end

    spawn { server.serve(server_t) }

    client = JSON::RPC::Client.new(client_t)
    begin
      # Shared typed contracts
      client.call(TestContracts::ADD, AddParams.new(20, 22)).should eq(42_i64)
      client.call(TestContracts::SUB_TUP, {100_i64, 58_i64}).should eq(42_i64)
      client.call(TestContracts::PING).should eq("pong")
      client.call(TestContracts::GET_USER, {id: 7_i64}).should eq(User.new(7, "Bond"))
      client.call(TestContracts::GET_USER, {id: 99_i64}).should be_nil

      # Ad-hoc typed call
      client.call("math.add", AddParams.new(1, 2), as: Int64).should eq(3_i64)
      client.call("ping", as: String).should eq("pong")

      # Notification
      client.notify(TestContracts::LOG, LogParams.new("info", "started"))
      received = logs.receive
      received.level.should eq("info")
      received.message.should eq("started")

      # RemoteError with typed data
      err = expect_raises(JSON::RPC::RemoteError, "Custom error") do
        client.call("fail.typed", as: Nil)
      end
      err.code.should eq(-32005)
      detail = err.data_as(ErrorDetail)
      detail.should_not be_nil
      if detail
        detail.field.should eq("id")
        detail.reason.should eq("bad")
      end

      # Typed batch with mixed success, notification, and error
      r1, r2, r3 = client.batch do |batch|
        p1 = batch.call(TestContracts::ADD, AddParams.new(5, 6))
        p2 = batch.call(TestContracts::PING)
        batch.notify(TestContracts::LOG, LogParams.new("debug", "in-batch"))
        p3 = batch.call("nonexistent", as: String)
        {p1, p2, p3}
      end

      r1.success?.should be_true
      r1.value.should eq(11_i64)
      r2.value.should eq("pong")
      r3.error?.should be_true
      r3.error.try(&.code).should eq(JSON::RPC::ErrorCode::METHOD_NOT_FOUND)
      expect_raises(JSON::RPC::RemoteError) { r3.value }
      logs.receive.message.should eq("in-batch")
    ensure
      client.close
    end
  end

  it "works end-to-end over Line and ContentLength transports using OS pipes" do
    [
      ->(reader : IO, writer : IO) { JSON::RPC::Transports::Line.new(reader, writer, close_io: true).as(JSON::RPC::Transport) },
      ->(reader : IO, writer : IO) { JSON::RPC::Transports::ContentLength.new(reader, writer, close_io: true).as(JSON::RPC::Transport) },
    ].each do |factory|
      c2s_r, c2s_w = IO.pipe
      s2c_r, s2c_w = IO.pipe

      server_t = factory.call(c2s_r, s2c_w)
      client_t = factory.call(s2c_r, c2s_w)

      server = JSON::RPC::Server.new
      server.handle(TestContracts::ADD) { |params| params.a + params.b }
      spawn { server.serve(server_t) }

      client = JSON::RPC::Client.new(client_t)
      begin
        client.call(TestContracts::ADD, AddParams.new(123, 456)).should eq(579_i64)
      ensure
        client.close
      end
    end
  end

  it "correlates concurrent out-of-order responses across multiple fibers" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair

    # Use Connection on server side so requests execute concurrently in separate fibers
    server_conn = JSON::RPC::Connection.new(server_t)
    server_conn.method("slow", NamedTuple(id: Int64, delay_ms: Int64), Int64) do |params|
      sleep params[:delay_ms].milliseconds
      params[:id] * 10
    end
    server_conn.start

    client = JSON::RPC::Client.new(client_t)
    results = Channel(Tuple(Int64, Int64)).new(3)

    begin
      [{1_i64, 60_i64}, {2_i64, 10_i64}, {3_i64, 30_i64}].each do |id, delay|
        spawn do
          val = client.call("slow", {id: id, delay_ms: delay}, as: Int64)
          results.send({id, val})
        end
      end

      got = Hash(Int64, Int64).new
      3.times do
        id, val = results.receive
        got[id] = val
      end

      got.should eq({1_i64 => 10_i64, 2_i64 => 20_i64, 3_i64 => 30_i64})
    ensure
      client.close
      server_conn.close
    end
  end

  it "supports bidirectional peer callbacks without deadlocking" do
    peer_a_t, peer_b_t = JSON::RPC::Transports::Memory.pair

    peer_a = JSON::RPC::Connection.new(peer_a_t)
    peer_b = JSON::RPC::Connection.new(peer_b_t)

    # Peer A exposes "client.double"
    peer_a.method("client.double", NamedTuple(n: Int64), Int64) { |params| params[:n] * 2 }

    # Peer B exposes "server.compute" which calls back into Peer A's "client.double"
    peer_b.method("server.compute", NamedTuple(n: Int64), Int64) do |params|
      doubled = peer_b.call("client.double", {n: params[:n]}, as: Int64)
      doubled + 1
    end

    peer_a.start
    peer_b.start

    begin
      peer_a.call("server.compute", {n: 20_i64}, as: Int64).should eq(41_i64)
    ensure
      peer_a.close
      peer_b.close
    end
  end

  it "raises TimeoutError when a request exceeds its timeout" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair

    server_conn = JSON::RPC::Connection.new(server_t)
    server_conn.method("hang", returns: String) do
      sleep 5.seconds
      "late"
    end
    server_conn.start

    client = JSON::RPC::Client.new(client_t, default_timeout: 50.milliseconds)
    begin
      expect_raises(JSON::RPC::TimeoutError) do
        client.call("hang", as: String)
      end
    ensure
      client.close
      server_conn.close
    end
  end

  it "fails pending requests with TransportError when the peer disconnects" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair

    spawn do
      # Read the request, then immediately drop the connection without replying
      server_t.read_message
      server_t.close
    end

    client = JSON::RPC::Client.new(client_t)
    begin
      expect_raises(JSON::RPC::TransportError) do
        client.call(TestContracts::PING)
      end
    ensure
      client.close
    end
  end
end
