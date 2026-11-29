require "openssl"

# The RSA key that blind-signs donation receipts, read once from credentials.
class BlindTokenKey
  class << self
    def private_key
      @private_key ||= begin
        pem = Rails.application.credentials.dig(:pro_token, :rsa_private_key)
        raise "Blind token RSA key not configured" if pem.blank?

        OpenSSL::PKey::RSA.new(pem)
      end
    end

    def public_key
      @public_key ||= private_key.public_key
    end

    # Forgets the loaded key, so the next call reads credentials again.
    def reset!
      @private_key = nil
      @public_key = nil
    end
  end
end
