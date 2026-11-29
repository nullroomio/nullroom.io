require "test_helper"
require_relative "../support/credentials_helper"

class BlindTokenGateTestController < ApplicationController
  before_action :require_blind_token!

  def show
    render json: { ok: true }
  end
end

class ApplicationControllerTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers
  include CredentialsHelper

  parallelize(workers: 1)

  setup do
    Rails.application.routes.disable_clear_and_finalize = true
    Rails.application.routes.draw do
      get "/test_blind_token_gate" => "blind_token_gate_test#show"
    end
  end

  teardown do
    travel_back
    Rails.application.reload_routes!
  end

  test "require_blind_token consumes the token and rejects replay after unlock expiry" do
    verifier = FakeVerifier.new
    headers = {
      "X-Blind-Token-Message" => "aa",
      "X-Blind-Token-Signature" => "bb"
    }

    with_stubbed_verifier(verifier) do
      get "/test_blind_token_gate", headers: headers
      assert_response :success
      assert_equal 1, verifier.consume_calls

      get "/test_blind_token_gate", headers: headers
      assert_response :success
      assert_equal 1, verifier.consume_calls

      travel Nullroom::Config::DONATION_SESSION_UNLOCK_TTL_SECONDS + 1

      get "/test_blind_token_gate", headers: headers
      assert_response :unauthorized
      assert_equal "invalid_blind_token", response.parsed_body.fetch("error")
      assert_equal 2, verifier.consume_calls
    end
  end

  test "require_blind_token rejects a request without a token" do
    get "/test_blind_token_gate"

    assert_response :unauthorized
    assert_equal "missing_blind_token", response.parsed_body.fetch("error")
  end

  test "require_blind_token lets a real token in once and refuses it in a new session" do
    token = blind_token
    headers = { "X-Blind-Token-Message" => token[:message_hex], "X-Blind-Token-Signature" => token[:signature_hex] }

    with_blind_token_key do
      get "/test_blind_token_gate", headers: headers
      assert_response :success

      reset!
      get "/test_blind_token_gate", headers: headers
      assert_response :unauthorized
      assert_equal "invalid_blind_token", response.parsed_body.fetch("error")
    end
  ensure
    REDIS.del("blind:spent:#{Digest::SHA256.hexdigest([ token[:message_hex] ].pack('H*'))}")
  end

  test "require_blind_token rejects a forged token" do
    key = CredentialsHelper.blind_token_key
    n = key.n.to_i
    s = SecureRandom.random_number(n)
    headers = { "X-Blind-Token-Message" => s.pow(key.e.to_i, n).to_s(16), "X-Blind-Token-Signature" => s.to_s(16) }

    with_blind_token_key do
      get "/test_blind_token_gate", headers: headers
    end

    assert_response :unauthorized
    assert_equal "invalid_blind_token", response.parsed_body.fetch("error")
  end

  test "require_blind_token fails closed when the key is missing" do
    BlindTokenKey.reset!
    get "/test_blind_token_gate", headers: { "X-Blind-Token-Message" => "aa", "X-Blind-Token-Signature" => "bb" }

    assert_response :service_unavailable
    assert_equal "token_verification_failed", response.parsed_body.fetch("error")
  end

  private

  def with_stubbed_verifier(verifier)
    original_new = BlindTokenVerifier.method(:new)
    BlindTokenVerifier.singleton_class.define_method(:new) { verifier }
    yield
  ensure
    BlindTokenVerifier.singleton_class.define_method(:new) do |*args, **kwargs, &block|
      original_new.call(*args, **kwargs, &block)
    end
  end

  class FakeVerifier
    attr_reader :consume_calls

    def initialize
      @consume_calls = 0
      @spent = false
    end

    def consume!(message_hex:, signature_hex:)
      _ = message_hex
      _ = signature_hex
      @consume_calls += 1
      return false if @spent

      @spent = true
      true
    end
  end
end
