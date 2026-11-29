# frozen_string_literal: true

require "test_helper"
require_relative "../support/credentials_helper"

class CloudflareTurnServiceTest < ActiveSupport::TestCase
  include CredentialsHelper

  CREDENTIALS = { cloudflare: { turn_key_id: "test-key-id", turn_api_token: "test-api-token" } }.freeze

  # What Cloudflare's generate-ice-servers returns, alternate ports included.
  ICE_SERVERS = [
    { "urls" => [ "stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53" ] },
    {
      "urls" => [
        "turn:turn.cloudflare.com:3478?transport=udp",
        "turn:turn.cloudflare.com:53?transport=udp",
        "turn:turn.cloudflare.com:3478?transport=tcp",
        "turn:turn.cloudflare.com:80?transport=tcp",
        "turns:turn.cloudflare.com:5349?transport=tcp",
        "turns:turn.cloudflare.com:443?transport=tcp"
      ],
      "username" => "user",
      "credential" => "secret"
    }
  ].freeze

  # Stands in for Net::HTTP: records the connection and answers every request.
  class FakeHttp
    attr_reader :host, :port, :requests
    attr_accessor :use_ssl

    def initialize(host, port, respond)
      @host = host
      @port = port
      @respond = respond
      @requests = []
    end

    def request(request)
      @requests << request
      @respond.call(request)
    end
  end

  test "raises without Cloudflare credentials" do
    error = assert_raises(RuntimeError) { CloudflareTurnService.new }

    assert_includes error.message, "not configured"
  end

  test "asks Cloudflare for ICE servers with the key id, token and ttl" do
    http = with_cloudflare(->(_request) { ok(ICE_SERVERS) }) do
      CloudflareTurnService.new.generate_ice_servers(ttl: 600)
    end

    request = http.requests.sole
    assert_equal [ "rtc.live.cloudflare.com", 443 ], [ http.host, http.port ]
    assert http.use_ssl
    assert_equal "/v1/turn/keys/test-key-id/credentials/generate-ice-servers", request.path
    assert_equal "Bearer test-api-token", request["Authorization"]
    assert_equal({ "ttl" => 600 }, JSON.parse(request.body))
  end

  test "drops the port 53 and 80 URLs and keeps the rest" do
    servers = nil
    with_cloudflare(->(_request) { ok(ICE_SERVERS) }) do
      servers = CloudflareTurnService.new.generate_ice_servers
    end

    assert_equal [ "stun:stun.cloudflare.com:3478" ], servers[0]["urls"]
    assert_equal [
      "turn:turn.cloudflare.com:3478?transport=udp",
      "turn:turn.cloudflare.com:3478?transport=tcp",
      "turns:turn.cloudflare.com:5349?transport=tcp",
      "turns:turn.cloudflare.com:443?transport=tcp"
    ], servers[1]["urls"]
    assert_equal [ "user", "secret" ], servers[1].values_at("username", "credential")
  end

  test "drops a server left with no URLs and keeps one without a URL list" do
    response = [ { "urls" => [ "stun:stun.cloudflare.com:53" ] }, { "credential" => "x" } ]
    servers = nil
    with_cloudflare(->(_request) { ok(response) }) do
      servers = CloudflareTurnService.new.generate_ice_servers
    end

    assert_equal [ { "credential" => "x" } ], servers
  end

  test "raises when Cloudflare answers with an error" do
    error = assert_raises(RuntimeError) do
      with_cloudflare(->(_request) { response(Net::HTTPUnauthorized, "401", "bad token") }) do
        CloudflareTurnService.new.generate_ice_servers
      end
    end

    assert_includes error.message, "Failed to generate TURN credentials"
  end

  test "raises when Cloudflare can't be reached" do
    assert_raises(RuntimeError) do
      with_cloudflare(->(_request) { raise SocketError, "getaddrinfo failed" }) do
        CloudflareTurnService.new.generate_ice_servers
      end
    end
  end

  private

  # Runs the block with credentials set and Net::HTTP.new answering through
  # `respond`, and returns the fake connection.
  def with_cloudflare(respond)
    http = nil
    original_new = Net::HTTP.method(:new)
    Net::HTTP.singleton_class.define_method(:new) { |host, port| http = FakeHttp.new(host, port, respond) }

    with_credentials(CREDENTIALS) { yield }
    http
  ensure
    Net::HTTP.singleton_class.define_method(:new, original_new)
  end

  def ok(ice_servers)
    response(Net::HTTPCreated, "201", JSON.generate({ "iceServers" => ice_servers }))
  end

  def response(klass, code, body)
    klass.new("1.1", code, "").tap do |response|
      response.instance_variable_set(:@read, true)
      response.body = body
    end
  end
end
