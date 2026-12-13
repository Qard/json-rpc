require "../spec_helper"

describe JSON::RPC::Router do
  it "dispatches typed methods using shared contracts and ad-hoc registrations" do
    router = JSON::RPC::Router.new
    router.handle(TestContracts::ADD) { |params| params.a + params.b }
    router.handle(TestContracts::SUB_TUP) { |tuple| tuple[0] - tuple[1] }
    router.handle(TestContracts::PING) { "pong" }
    router.handle(TestContracts::GET_USER) do |params|
      params[:id] == 1 ? User.new(1, "Alice") : nil
    end
    router.method("echo", returns: String) { "ok" }
    router.method_raw("raw.id", &.id.to_json)

    res1 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"math.add","params":{"a":10,"b":25},"id":1}))
    res1["result"].should eq(35)
    res1["id"].should eq(1)

    res2 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"math.sub","params":[42,23],"id":2}))
    res2["result"].should eq(19)

    res3 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"ping","id":"p1"}))
    res3["result"].should eq("pong")
    res3["id"].should eq("p1")

    res4 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"user.get","params":{"id":1},"id":4}))
    res4["result"]["name"].should eq("Alice")

    res5 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"user.get","params":{"id":99},"id":5}))
    res5["result"].raw.should be_nil

    res6 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"echo","id":6}))
    res6["result"].should eq("ok")

    res7 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"raw.id","id":77}))
    res7["result"].should eq(77)
  end

  it "dispatches typed notifications without returning a response" do
    logs = [] of LogParams
    shutdown_called = false
    side_effect = 0_i64

    router = JSON::RPC::Router.new
    router.on(TestContracts::LOG) { |params| logs << params }
    router.on(TestContracts::SHUTDOWN) { shutdown_called = true }
    router.handle(TestContracts::ADD) do |params|
      side_effect = params.a + params.b
      side_effect
    end

    router.handle_json(%({"jsonrpc":"2.0","method":"log.emit","params":{"level":"warn","message":"hi"}})).should be_nil
    logs.size.should eq(1)
    logs.first.level.should eq("warn")
    logs.first.message.should eq("hi")

    router.handle_json(%({"jsonrpc":"2.0","method":"shutdown"})).should be_nil
    shutdown_called.should be_true

    # Regular method called as a notification executes without returning a response
    router.handle_json(%({"jsonrpc":"2.0","method":"math.add","params":{"a":3,"b":4}})).should be_nil
    side_effect.should eq(7)
  end

  it "returns spec-compliant error responses" do
    caught = [] of Exception
    router = JSON::RPC::Router.new
    router.on_error { |ex, _req| caught << ex }
    router.handle(TestContracts::ADD) { |params| params.a + params.b }
    router.method("fail.custom", returns: Nil) do
      detail = JSON.parse(ErrorDetail.new("email", "invalid").to_json)
      raise JSON::RPC::Error.new(-32001, "Validation failed", detail)
    end
    router.method("fail.boom", returns: Nil) do
      raise "secret database password"
    end

    # Parse error
    parse_err = handle_and_parse(router, "{invalid")
    parse_err["error"]["code"].should eq(-32700)
    parse_err["id"].raw.should be_nil

    # Method not found
    not_found = handle_and_parse(router, %({"jsonrpc":"2.0","method":"nope","id":1}))
    not_found["error"]["code"].should eq(-32601)
    not_found["id"].should eq(1)

    # Invalid params (wrong type / missing required field)
    bad_params = handle_and_parse(router, %({"jsonrpc":"2.0","method":"math.add","params":{"a":"nope"},"id":2}))
    bad_params["error"]["code"].should eq(-32602)

    # Missing required params
    missing_params = handle_and_parse(router, %({"jsonrpc":"2.0","method":"math.add","id":3}))
    missing_params["error"]["code"].should eq(-32602)

    # Custom JSON::RPC::Error with structured data
    custom = handle_and_parse(router, %({"jsonrpc":"2.0","method":"fail.custom","id":4}))
    custom["error"]["code"].should eq(-32001)
    custom["error"]["message"].should eq("Validation failed")
    custom["error"]["data"]["field"].should eq("email")

    # Unexpected exception hides internal details by default
    boom = handle_and_parse(router, %({"jsonrpc":"2.0","method":"fail.boom","id":5}))
    boom["error"]["code"].should eq(-32603)
    boom["error"]["message"].should eq("Internal error")
    caught.size.should eq(1)

    # When expose_internal_errors is enabled, includes exception message
    router.expose_internal_errors = true
    boom2 = handle_and_parse(router, %({"jsonrpc":"2.0","method":"fail.boom","id":6}))
    boom2["error"]["message"].should eq("secret database password")
  end

  it "handles JSON-RPC 2.0 batch requests and notification-only batches" do
    notified = [] of String
    router = JSON::RPC::Router.new
    router.handle(TestContracts::ADD) { |params| params.a + params.b }
    router.handle(TestContracts::PING) { "pong" }
    router.on(TestContracts::LOG) { |params| notified << params.message }

    batch = %([
      {"jsonrpc":"2.0","method":"math.add","params":{"a":1,"b":2},"id":"1"},
      {"jsonrpc":"2.0","method":"log.emit","params":{"level":"info","message":"hello"}},
      {"foo":"bar"},
      {"jsonrpc":"2.0","method":"missing","id":"2"},
      {"jsonrpc":"2.0","method":"ping","id":"3"}
    ])

    responses = handle_and_parse(router, batch).as_a
    responses.size.should eq(4)
    responses[0]["result"].should eq(3)
    responses[0]["id"].should eq("1")
    responses[1]["error"]["code"].should eq(-32600)
    responses[1]["id"].raw.should be_nil
    responses[2]["error"]["code"].should eq(-32601)
    responses[2]["id"].should eq("2")
    responses[3]["result"].should eq("pong")
    responses[3]["id"].should eq("3")
    notified.should eq(["hello"])

    # Notification-only batch MUST return nil
    notif_batch = %([
      {"jsonrpc":"2.0","method":"log.emit","params":{"level":"info","message":"a"}},
      {"jsonrpc":"2.0","method":"log.emit","params":{"level":"info","message":"b"}}
    ])
    router.handle_json(notif_batch).should be_nil
    notified.should eq(["hello", "a", "b"])
  end
end
