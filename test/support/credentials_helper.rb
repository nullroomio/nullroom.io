# frozen_string_literal: true

require "openssl"

# Tests run with empty credentials. These helpers stand in for the few values
# a test needs, and only for the block.
module CredentialsHelper
  # One 2048-bit key per test process; generating one takes a moment.
  def self.blind_token_key
    @blind_token_key ||= OpenSSL::PKey::RSA.new(2048)
  end

  def with_credentials(values)
    credentials = Rails.application.credentials
    credentials.singleton_class.define_method(:dig) { |*keys| values.dig(*keys) }
    yield
  ensure
    credentials.singleton_class.remove_method(:dig)
  end

  def with_blind_token_key(key = CredentialsHelper.blind_token_key, &block)
    BlindTokenKey.reset!
    with_credentials({ pro_token: { rsa_private_key: key.to_pem } }, &block)
  ensure
    BlindTokenKey.reset!
  end

  # Signs a 32-byte message the way a finished blind token is signed.
  def blind_token(key = CredentialsHelper.blind_token_key, message: Random.bytes(32))
    signature = key.sign_pss("SHA384", message, salt_length: 0, mgf1_hash: "SHA384")
    { message_hex: message.unpack1("H*"), signature_hex: signature.unpack1("H*") }
  end
end
