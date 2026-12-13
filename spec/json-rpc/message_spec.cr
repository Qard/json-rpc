require "../spec_helper"

describe JSON::RPC::Parser do
  describe "serialization" do
    it "serializes typed Request with params" do
      req = TestContracts::ADD.build_request(1_i64, AddParams.new(2, 3))
      parsed = JSON.parse(req.to_json)
      parsed["jsonrpc"].should eq("2.0")
      parsed["id"].should eq(1)
      parsed["method"].should eq("math.add")
      parsed["params"]["a"].should eq(2)
      parsed["params"]["b"].should eq(3)
    end

    it "serializes Request with nil id explicitly and omits nil params" do
      req = TestContracts::PING.build_request(nil)
      parsed = JSON.parse(req.to_json).as_h
      parsed["jsonrpc"].should eq("2.0")
      parsed.has_key?("id").should be_true
      parsed["id"].raw.should be_nil
      parsed["method"].should eq("ping")
      parsed.has_key?("params").should be_false
    end

    it "serializes Notification without id member" do
      notif = TestContracts::LOG.build(LogParams.new("info", "hello"))
      parsed = JSON.parse(notif.to_json).as_h
      parsed["jsonrpc"].should eq("2.0")
      parsed.has_key?("id").should be_false
      parsed["method"].should eq("log.emit")
      parsed["params"]["level"].should eq("info")
    end

    it "serializes Response with result: null and error responses" do
      ok_nil = JSON::RPC::Response(User?).ok(1_i64, nil)
      parsed_ok = JSON.parse(ok_nil.to_json).as_h
      parsed_ok.has_key?("result").should be_true
      parsed_ok["result"].raw.should be_nil
      parsed_ok.has_key?("error").should be_false
      ok_nil.success?.should be_true
      ok_nil.unwrap.should be_nil

      err = JSON::RPC::Response(Int64).err("abc", JSON::RPC::ErrorObject.invalid_params("bad input"))
      parsed_err = JSON.parse(err.to_json).as_h
      parsed_err["id"].should eq("abc")
      parsed_err["error"]["code"].should eq(-32602)
      parsed_err.has_key?("result").should be_false
      err.error?.should be_true
      expect_raises(JSON::RPC::RemoteError, "bad input") { err.unwrap }
    end
  end

  describe "parsing" do
    it "parses a valid request with integer id and object params" do
      payload = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","method":"math.add","params":{"a":2,"b":3},"id":42}))
      payload.batch?.should be_false
      req = payload.single.as(JSON::RPC::RawRequest)
      req.request?.should be_true
      req.notification?.should be_false
      req.id.should eq(42_i64)
      req.method.should eq("math.add")
      params = req.parse_params(AddParams)
      params.a.should eq(2)
      params.b.should eq(3)
    end

    it "parses a valid request with string id and positional array params" do
      payload = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","method":"math.sub","params":[10,4],"id":"req-1"}))
      req = payload.single.as(JSON::RPC::RawRequest)
      req.id.should eq("req-1")
      req.parse_params(Tuple(Int64, Int64)).should eq({10_i64, 4_i64})
    end

    it "distinguishes notification (no id) from request with id: null" do
      notif_payload = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","method":"ping"}))
      notif = notif_payload.single.as(JSON::RPC::RawRequest)
      notif.notification?.should be_true
      notif.has_id?.should be_false

      null_id_payload = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","method":"ping","id":null}))
      null_req = null_id_payload.single.as(JSON::RPC::RawRequest)
      null_req.request?.should be_true
      null_req.has_id?.should be_true
      null_req.id.should be_nil
    end

    it "parses success and error responses" do
      ok = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","result":null,"id":1})).single.as(JSON::RPC::RawResponse)
      ok.success?.should be_true
      ok.result_as(User?).should be_nil

      err = JSON::RPC::Parser.parse(%({"jsonrpc":"2.0","error":{"code":-32601,"message":"Method not found"},"id":1})).single.as(JSON::RPC::RawResponse)
      err.error?.should be_true
      err.error.try(&.code).should eq(-32601)
    end

    it "raises ParseError on malformed JSON" do
      expect_raises(JSON::RPC::ParseError) do
        JSON::RPC::Parser.parse(%({"jsonrpc": "2.0", "method": "foobar, "params": "bar", "baz]))
      end
    end

    it "raises InvalidRequestError on empty batch or primitive payload" do
      expect_raises(JSON::RPC::InvalidRequestError) do
        JSON::RPC::Parser.parse("[]")
      end

      expect_raises(JSON::RPC::InvalidRequestError) do
        JSON::RPC::Parser.parse("123")
      end
    end

    it "returns ErrorObject for invalid request objects" do
      cases = [
        %({"jsonrpc":"1.0","method":"ping","id":1}),
        %({"method":"ping","id":1}),
        %({"jsonrpc":"2.0","method":123,"id":1}),
        %({"jsonrpc":"2.0","method":"ping","params":"not-structured","id":1}),
        %({"jsonrpc":"2.0","method":"ping","id":1.5}),
        %({"jsonrpc":"2.0","method":"ping","id":true}),
        %({"jsonrpc":"2.0","result":1,"error":{"code":-1,"message":"x"},"id":1}),
        %({"jsonrpc":"2.0","result":1}),
        %({"jsonrpc":"2.0"}),
      ]

      cases.each do |raw|
        item = JSON::RPC::Parser.parse(raw).single
        item.should be_a(JSON::RPC::ErrorObject), "Expected ErrorObject for #{raw}"
        item.as(JSON::RPC::ErrorObject).code.should eq(JSON::RPC::ErrorCode::INVALID_REQUEST)
      end
    end

    it "parses a batch with mixed valid and invalid elements" do
      payload = JSON::RPC::Parser.parse(%([1, {"extra": 123, "jsonrpc":"2.0","method":"ping","id":2}]))
      payload.batch?.should be_true
      payload.items.size.should eq(2)
      payload.items[0].should be_a(JSON::RPC::ErrorObject)
      payload.items[1].should be_a(JSON::RPC::RawRequest)
    end
  end
end
