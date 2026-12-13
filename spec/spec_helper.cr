require "spec"
require "../src/json-rpc"

struct AddParams
  include JSON::Serializable

  getter a : Int64
  getter b : Int64

  def initialize(@a : Int64, @b : Int64)
  end
end

struct User
  include JSON::Serializable

  getter id : Int64
  getter name : String

  def initialize(@id : Int64, @name : String)
  end
end

struct LogParams
  include JSON::Serializable

  getter level : String
  getter message : String

  def initialize(@level : String, @message : String)
  end
end

struct ErrorDetail
  include JSON::Serializable

  getter field : String
  getter reason : String

  def initialize(@field : String, @reason : String)
  end
end

module TestContracts
  ADD      = JSON::RPC::Method(AddParams, Int64).new("math.add")
  SUB_TUP  = JSON::RPC::Method(Tuple(Int64, Int64), Int64).new("math.sub")
  PING     = JSON::RPC::Method(Nil, String).new("ping")
  GET_USER = JSON::RPC::Method(NamedTuple(id: Int64), User?).new("user.get")
  LOG      = JSON::RPC::NotificationSpec(LogParams).new("log.emit")
  SHUTDOWN = JSON::RPC::NotificationSpec(Nil).new("shutdown")
end

def handle_and_parse(router : JSON::RPC::Router, payload : String) : JSON::Any
  raw = router.handle_json(payload)
  fail("Expected JSON-RPC response, got nil") if raw.nil?
  JSON.parse(raw)
end
