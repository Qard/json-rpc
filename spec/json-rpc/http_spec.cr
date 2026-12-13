require "../spec_helper"

describe "HTTPHandler and HTTPClient" do
  it "serves typed calls, notifications, batches, and enforces HTTP semantics" do
    logs = [] of LogParams

    server = JSON::RPC::Server.new
    server.handle(TestContracts::ADD) { |params| params.a + params.b }
    server.handle(TestContracts::PING) { "pong" }
    server.on(TestContracts::LOG) { |params| logs << params }

    rpc_handler = JSON::RPC::HTTPHandler.new(server, path: "/rpc")
    http_server = HTTP::Server.new([rpc_handler]) do |ctx|
      ctx.response.status = HTTP::Status::NOT_FOUND
      ctx.response.print("not found")
    end

    address = http_server.bind_tcp("127.0.0.1", 0)
    spawn { http_server.listen }

    begin
      url = "http://127.0.0.1:#{address.port}/rpc"
      client = JSON::RPC::HTTPClient.new(url)

      # Typed contract calls
      client.call(TestContracts::ADD, AddParams.new(10, 32)).should eq(42_i64)
      client.call(TestContracts::PING).should eq("pong")
      client.call("math.add", AddParams.new(3, 4), as: Int64).should eq(7_i64)

      # Notification returns 204 No Content
      client.notify(TestContracts::LOG, LogParams.new("info", "via-http"))
      logs.size.should eq(1)
      logs.first.message.should eq("via-http")

      # Typed batch over single HTTP POST
      r1, r2 = client.batch do |batch|
        {
          batch.call(TestContracts::ADD, AddParams.new(1, 2)),
          batch.call(TestContracts::PING),
        }
      end
      r1.value.should eq(3_i64)
      r2.value.should eq("pong")

      # Remote error handling
      err = expect_raises(JSON::RPC::RemoteError) do
        client.call("unknown.method", as: String)
      end
      err.code.should eq(JSON::RPC::ErrorCode::METHOD_NOT_FOUND)

      # Non-POST returns 405 Method Not Allowed
      get_res = HTTP::Client.get(url)
      get_res.status.should eq(HTTP::Status::METHOD_NOT_ALLOWED)
      get_res.headers["Allow"].should eq("POST")

      # Non-matching path falls through to next handler
      other_res = HTTP::Client.get("http://127.0.0.1:#{address.port}/other")
      other_res.status.should eq(HTTP::Status::NOT_FOUND)
    ensure
      http_server.close
    end
  end
end
