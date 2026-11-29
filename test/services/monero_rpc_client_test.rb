require "test_helper"

class MoneroRpcClientTest < ActiveSupport::TestCase
  test "call returns parsed result on successful response" do
    client = new_client
    client.digest_response = http_ok({ result: { "address" => "84abc" } })

    result = client.call("create_address", account_index: 0)
    assert_equal({ "address" => "84abc" }, result)
  end

  test "call uses curl fallback when digest request returns 401" do
    client = new_client
    client.digest_response = Net::HTTPUnauthorized.new("1.1", "401", "Unauthorized")
    client.fallback_response = http_ok({ result: { "ok" => true } })

    result = client.call("incoming_transfers", transfer_type: "available")
    assert_equal({ "ok" => true }, result)
    assert_equal true, client.fallback_called
  end

  test "call raises for non-success http response" do
    client = new_client
    response = Net::HTTPBadGateway.new("1.1", "502", "Bad Gateway")
    response.instance_variable_set(:@read, true)
    response.body = "gateway error"
    client.digest_response = response

    error = assert_raises(RuntimeError) { client.call("incoming_transfers") }
    assert_includes error.message, "Monero RPC HTTP error 502"
  end

  test "call raises for rpc-level error payload" do
    client = new_client
    client.digest_response = http_ok({ error: { code: -1, message: "boom" } })

    error = assert_raises(RuntimeError) { client.call("incoming_transfers") }
    assert_includes error.message, "Monero RPC error"
  end

  test "answers the digest challenge and sends the request again" do
    challenge = 'Digest realm="monero-rpc", nonce="abc123", qop="auth", algorithm=MD5, opaque="xyz"'
    client, http = wire_client(unauthorized(challenge), http_ok({ result: { "height" => 7 } }))

    assert_equal({ "height" => 7 }, client.call("get_height"))

    first, second = http.requests
    assert_nil first["Authorization"]
    assert_equal JSON.parse(first.body), JSON.parse(second.body)
    assert_equal "/json_rpc", second.path

    auth = digest_fields(second["Authorization"])
    ha1 = Digest::MD5.hexdigest("rpc-user:monero-rpc:rpc-pass")
    ha2 = Digest::MD5.hexdigest("POST:/json_rpc")
    assert_equal Digest::MD5.hexdigest("#{ha1}:abc123:00000001:#{auth['cnonce']}:auth:#{ha2}"), auth["response"]
    assert_equal({ "username" => "rpc-user", "realm" => "monero-rpc", "nonce" => "abc123", "uri" => "/json_rpc", "opaque" => "xyz", "qop" => "auth", "nc" => "00000001" },
      auth.slice("username", "realm", "nonce", "uri", "opaque", "qop", "nc"))
  end

  test "supports MD5-sess and auth-int" do
    challenge = 'Digest realm="r", nonce="n", qop="auth-int", algorithm=MD5-sess'
    client, http = wire_client(unauthorized(challenge), http_ok({ result: {} }))
    client.call("get_height")

    request = http.requests.last
    auth = digest_fields(request["Authorization"])
    ha1 = Digest::MD5.hexdigest("#{Digest::MD5.hexdigest('rpc-user:r:rpc-pass')}:n:#{auth['cnonce']}")
    ha2 = Digest::MD5.hexdigest("POST:/json_rpc:#{Digest::MD5.hexdigest(request.body)}")
    assert_equal Digest::MD5.hexdigest("#{ha1}:n:00000001:#{auth['cnonce']}:auth-int:#{ha2}"), auth["response"]
  end

  test "answers a challenge without qop" do
    client, http = wire_client(unauthorized('Digest realm="r", nonce="n"'), http_ok({ result: {} }))
    client.call("get_height")

    auth = digest_fields(http.requests.last["Authorization"])
    expected = Digest::MD5.hexdigest("#{Digest::MD5.hexdigest('rpc-user:r:rpc-pass')}:n:#{Digest::MD5.hexdigest('POST:/json_rpc')}")
    assert_equal expected, auth["response"]
    assert_nil auth["qop"]
  end

  test "uses the first of several challenges" do
    challenge = 'Digest realm="first", nonce="n1", algorithm=MD5, Digest realm="second", nonce="n2", algorithm=MD5-sess'
    client, http = wire_client(unauthorized(challenge), http_ok({ result: {} }))
    client.call("get_height")

    assert_equal [ "first", "n1", "MD5" ], digest_fields(http.requests.last["Authorization"]).values_at("realm", "nonce", "algorithm")
  end

  test "raises on an unsupported digest algorithm or a missing challenge" do
    client, = wire_client(unauthorized('Digest realm="r", nonce="n", algorithm=SHA-256'))
    assert_raises(RuntimeError, match: /Unsupported digest algorithm/) { client.call("get_height") }

    client, = wire_client(unauthorized(""))
    assert_raises(RuntimeError, match: /digest challenge missing/) { client.call("get_height") }
  end

  test "routes onion hosts through the Tor SOCKS proxy" do
    http = plain_client.send(:build_http_client, URI("http://example.onion:18083/json_rpc"))

    assert_equal [ "127.0.0.1", 9050 ], [ http.class.socks_server, http.class.socks_port ]
    assert_equal [ 20, 30 ], [ http.open_timeout, http.read_timeout ]
  end

  test "connects to clearnet hosts directly, with TLS for https" do
    http = plain_client.send(:build_http_client, URI("https://wallet.example:18083/json_rpc"))

    assert_equal Net::HTTP, http.class
    assert http.use_ssl?
  end

  test "refuses an onion host without a usable SOCKS proxy" do
    no_host = plain_client(tor_socks_host: "")
    bad_port = plain_client(tor_socks_port: 0)
    uri = URI("http://example.onion:18083/json_rpc")

    assert_raises(RuntimeError, match: /SOCKS host not configured/) { no_host.send(:build_http_client, uri) }
    assert_raises(RuntimeError, match: /Invalid Tor SOCKS port/) { bad_port.send(:build_http_client, uri) }
  end

  test "curl fallback sends digest credentials through Tor for onion hosts" do
    commands = []
    body = nil
    with_capture3(->(*cmd) { commands << cmd; [ '{"result":{}}', "", success ] }) do
      body = plain_client.send(:curl_digest_fallback, uri: URI("http://example.onion:18083/json_rpc"), body: "{}").body
    end

    assert_equal '{"result":{}}', body
    command = commands.sole
    assert_equal [ "--socks5-hostname", "127.0.0.1:9050" ], command[3, 2]
    assert_includes command, "--digest"
    assert_includes command, "rpc-user:rpc-pass"
  end

  test "curl fallback raises when curl fails" do
    with_capture3(->(*_cmd) { [ "", "connection refused", failure ] }) do
      assert_raises(RuntimeError, match: /curl fallback failed: connection refused/) do
        plain_client.send(:curl_digest_fallback, uri: URI("http://wallet.example/json_rpc"), body: "{}")
      end
    end
  end

  private

  # Stands in for Net::HTTP and answers requests with `responses` in turn.
  class FakeHttp
    attr_reader :requests

    def initialize(responses)
      @responses = responses
      @requests = []
    end

    def request(request)
      @requests << request
      @responses.shift
    end
  end

  class WiredMoneroRpcClient < MoneroRpcClient
    attr_accessor :http

    private

    def build_http_client(_uri)
      http
    end
  end

  def wire_client(*responses)
    client = WiredMoneroRpcClient.new(url: "http://wallet.example:18083/json_rpc", username: "rpc-user", password: "rpc-pass",
      tor_socks_host: "127.0.0.1", tor_socks_port: 9050)
    client.http = FakeHttp.new(responses)
    [ client, client.http ]
  end

  def unauthorized(challenge)
    Net::HTTPUnauthorized.new("1.1", "401", "Unauthorized").tap do |response|
      response["www-authenticate"] = challenge
      response.instance_variable_set(:@read, true)
      response.body = ""
    end
  end

  def digest_fields(header)
    header.delete_prefix("Digest ").scan(/(\w+)=(?:"([^"]*)"|([^,]+))/).to_h { |key, quoted, plain| [ key, quoted || plain ] }
  end

  def with_capture3(fake)
    original = Open3.method(:capture3)
    Open3.singleton_class.define_method(:capture3) { |*cmd| fake.call(*cmd) }
    yield
  ensure
    Open3.singleton_class.define_method(:capture3, original)
  end

  def success = Data.define(:success?).new(success?: true)
  def failure = Data.define(:success?).new(success?: false)

  def new_client
    TestMoneroRpcClient.new(
      url: "http://example.onion:18083/json_rpc",
      username: "rpc-user",
      password: "rpc-pass",
      tor_socks_host: "127.0.0.1",
      tor_socks_port: 9050
    )
  end

  # The real client, for the transport methods the test subclass replaces.
  def plain_client(tor_socks_host: "127.0.0.1", tor_socks_port: 9050)
    MoneroRpcClient.new(url: "http://example.onion:18083/json_rpc", username: "rpc-user", password: "rpc-pass",
      tor_socks_host: tor_socks_host, tor_socks_port: tor_socks_port)
  end

  def http_ok(payload_hash)
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = JSON.generate(payload_hash)
    response
  end

  class TestMoneroRpcClient < MoneroRpcClient
    attr_accessor :digest_response, :fallback_response, :fallback_called

    private

    def digest_authenticated_post(uri:, body:)
      digest_response
    end

    def curl_digest_fallback(uri:, body:)
      self.fallback_called = true
      fallback_response
    end
  end
end
