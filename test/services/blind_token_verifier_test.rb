# frozen_string_literal: true

require "test_helper"
require_relative "../support/credentials_helper"

class BlindTokenVerifierTest < ActiveSupport::TestCase
  include CredentialsHelper

  setup do
    @key = CredentialsHelper.blind_token_key
    @verifier = BlindTokenVerifier.new(public_key: @key.public_key)
    @spent_keys = []
  end

  teardown do
    REDIS.del(*@spent_keys) if @spent_keys.any?
  end

  test "accepts a token signed with the key" do
    assert @verifier.valid?(**blind_token)
  end

  test "rejects a token forged without the key: pick s, claim s^e mod n as the message" do
    n = @key.n.to_i
    s = SecureRandom.random_number(n)
    forged_message = s.pow(@key.e.to_i, n)

    assert_not @verifier.valid?(message_hex: forged_message.to_s(16), signature_hex: s.to_s(16))
  end

  test "rejects a forged 32-byte message with a made-up signature" do
    assert_not @verifier.valid?(message_hex: SecureRandom.hex(32), signature_hex: SecureRandom.hex(256))
  end

  test "rejects a signature for another message" do
    first = blind_token
    second = blind_token

    assert_not @verifier.valid?(message_hex: second[:message_hex], signature_hex: first[:signature_hex])
  end

  test "rejects a signature from another key" do
    other_key = OpenSSL::PKey::RSA.new(2048)

    assert_not @verifier.valid?(**blind_token(other_key))
  end

  test "rejects a message that isn't 32 bytes" do
    token = blind_token(message: Random.bytes(31))

    assert_not @verifier.valid?(**token)
  end

  test "rejects input that isn't hex" do
    token = blind_token

    assert_not @verifier.valid?(message_hex: "not-hex", signature_hex: token[:signature_hex])
    assert_not @verifier.valid?(message_hex: token[:message_hex], signature_hex: "")
    assert_not @verifier.valid?(message_hex: token[:message_hex][1..], signature_hex: token[:signature_hex])
  end

  test "rejects a signature longer than the modulus" do
    token = blind_token

    assert_not @verifier.valid?(message_hex: token[:message_hex], signature_hex: "01#{token[:signature_hex]}")
  end

  test "accepts a 0x prefix, upper case and a signature without leading zeros" do
    token = blind_token
    token = blind_token until token[:signature_hex].start_with?("0")
    signature = token[:signature_hex].sub(/\A0+/, "")

    assert @verifier.valid?(message_hex: "0x#{token[:message_hex].upcase}", signature_hex: "0X#{signature}")
  end

  test "consume! spends a token once" do
    token = track(blind_token)

    assert @verifier.consume!(**token)
    assert_not @verifier.consume!(**token)
  end

  test "consume! treats another spelling of a spent token as spent" do
    token = track(blind_token)

    assert @verifier.consume!(**token)
    assert_not @verifier.consume!(message_hex: "0x#{token[:message_hex].upcase}", signature_hex: token[:signature_hex])
  end

  test "consume! leaves an invalid token unrecorded" do
    token = track(blind_token)

    assert_not @verifier.consume!(message_hex: token[:message_hex], signature_hex: blind_token[:signature_hex])
    assert_nil REDIS.get(@spent_keys.last)
  end

  test "reads the public key from credentials" do
    with_blind_token_key do
      assert BlindTokenVerifier.new.valid?(**blind_token)
    end
  end

  test "raises without a key in credentials" do
    BlindTokenKey.reset!

    assert_raises(RuntimeError) { BlindTokenVerifier.new }
  end

  private

  def track(token)
    @spent_keys << "blind:spent:#{Digest::SHA256.hexdigest([ token[:message_hex] ].pack('H*'))}"
    token
  end
end
