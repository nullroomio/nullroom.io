require "digest"
require "openssl"

# Checks donation receipt tokens. A token is a random 32-byte message and an
# RSA blind signature over it, made as in RFC 9474 RSABSSA-SHA384-PSSZERO-
# Deterministic: the client PSS-encodes the message before blinding, so the
# finished signature is a standard RSA-PSS signature (SHA-384, MGF1-SHA-384,
# no salt). Without that encoding anyone could pick a signature s and claim
# s^e mod n as its message.
class BlindTokenVerifier
  MESSAGE_BYTES = 32
  HASH = "SHA384".freeze

  def initialize(public_key: BlindTokenKey.public_key)
    @public_key = public_key
    @signature_bytes = public_key.n.num_bytes
  end

  def valid?(message_hex:, signature_hex:)
    message = hex_to_bytes(message_hex)
    signature = hex_to_bytes(signature_hex, pad: true)
    return false unless message && signature
    return false unless message.bytesize == MESSAGE_BYTES
    return false if signature.bytesize > @signature_bytes

    signature = signature.rjust(@signature_bytes, "\x00".b)
    @public_key.verify_pss(HASH, signature, message, salt_length: 0, mgf1_hash: HASH)
  rescue OpenSSL::PKey::PKeyError
    false
  end

  # Consumes a token by atomically recording its message digest in Redis.
  # Returns false when token is invalid or already spent.
  def consume!(message_hex:, signature_hex:)
    return false unless valid?(message_hex: message_hex, signature_hex: signature_hex)

    # Keyed by the message bytes, so a 0x prefix or different case can't
    # spend the same token twice.
    spent_key = "blind:spent:#{Digest::SHA256.hexdigest(hex_to_bytes(message_hex))}"

    result = REDIS.set(
      spent_key,
      "1",
      nx: true,
      ex: Nullroom::Config::DONATION_SPENT_TOKEN_TTL_SECONDS
    )

    result == true || result == "OK"
  end

  private

  # The bytes the hex spells, or nil when it isn't hex. A signature is a
  # number, so `pad` lets it have an odd number of digits.
  def hex_to_bytes(value, pad: false)
    hex = value.to_s.delete_prefix("0x").delete_prefix("0X")
    hex = "0#{hex}" if pad && hex.length.odd?
    return nil unless hex.match?(/\A(\h\h)+\z/)

    [ hex ].pack("H*")
  end
end
