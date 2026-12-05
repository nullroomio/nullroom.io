require "test_helper"
require_relative "../support/credentials_helper"
require_relative "../support/forgery_protection_helper"

class BlindTokensControllerTest < ActionDispatch::IntegrationTest
  include CredentialsHelper
  include ForgeryProtectionHelper

  parallelize(workers: 1)

  setup do
    Rack::Attack.cache.store.clear
  end

  test "create payment session returns expected payload" do
    with_stubbed_redis do
      service = FakeMoneroService.new(
        create_subaddress_result: { subaddress: "84sub", address_index: 3 }
      )

      with_stubbed_monero_service(service) do
        post "/blind_tokens/session", as: :json
      end

      assert_response :success
      body = response.parsed_body

      assert_equal "84sub", body.fetch("subaddress")
      assert_equal "waiting", body.fetch("status")
      assert_equal Nullroom::Config::DONATION_AMOUNT_PICONERO, body.fetch("amount_piconero")
      assert_equal Nullroom::Config::DONATION_CONFIRMATIONS_REQUIRED, body.fetch("required_confirmations")
      assert body.fetch("payment_session_id").present?
    end
  end

  test "status endpoint transitions waiting detected confirming ready" do
    with_stubbed_redis do
      amount = Nullroom::Config::DONATION_AMOUNT_PICONERO
      required_confirmations = Nullroom::Config::DONATION_CONFIRMATIONS_REQUIRED

      statuses = [
        { total_received_piconero: 0, pending_amount_piconero: amount - 1, max_confirmations: 0, paid: false },
        { total_received_piconero: 0, pending_amount_piconero: amount, max_confirmations: 0, paid: false },
        { total_received_piconero: amount, pending_amount_piconero: 0, max_confirmations: required_confirmations - 1, paid: true },
        { total_received_piconero: amount, pending_amount_piconero: 0, max_confirmations: required_confirmations, paid: true }
      ]

      service = FakeMoneroService.new(
        create_subaddress_result: { subaddress: "84status", address_index: 5 },
        check_status_results: statuses
      )

      with_stubbed_monero_service(service) do
        post "/blind_tokens/session", as: :json
        assert_response :success
        session_id = response.parsed_body.fetch("payment_session_id")

        post "/blind_tokens/status", params: { payment_session_id: session_id }, as: :json
        assert_response :success
        assert_equal "waiting", response.parsed_body.fetch("status")

        post "/blind_tokens/status", params: { payment_session_id: session_id }, as: :json
        assert_response :success
        assert_equal "detected", response.parsed_body.fetch("status")

        post "/blind_tokens/status", params: { payment_session_id: session_id }, as: :json
        assert_response :success
        assert_equal "confirming", response.parsed_body.fetch("status")

        post "/blind_tokens/status", params: { payment_session_id: session_id }, as: :json
        assert_response :success
        assert_equal "ready", response.parsed_body.fetch("status")
      end
    end
  end

  test "sign returns payment_not_ready when status is not ready" do
    with_stubbed_redis do
      service = FakeMoneroService.new(
        create_subaddress_result: { subaddress: "84guard", address_index: 9 },
        check_status_results: [
          { total_received_piconero: 0, pending_amount_piconero: 0, max_confirmations: 0, paid: false }
        ]
      )

      with_stubbed_monero_service(service) do
        post "/blind_tokens/session", as: :json
        assert_response :success
        session_id = response.parsed_body.fetch("payment_session_id")

        post "/blind_tokens/sign",
          params: {
            payment_session_id: session_id,
            blinded_message: "deadbeef"
          },
          as: :json

        assert_response :unprocessable_entity
        assert_equal "payment_not_ready", response.parsed_body.fetch("error")
        assert_equal "waiting", response.parsed_body.fetch("status")
      end
    end
  end

  test "sign rejects second claim with different blinded message" do
    with_stubbed_redis do
      ready_status = {
        total_received_piconero: Nullroom::Config::DONATION_AMOUNT_PICONERO,
        pending_amount_piconero: 0,
        max_confirmations: Nullroom::Config::DONATION_CONFIRMATIONS_REQUIRED,
        paid: true
      }

      service = FakeMoneroService.new(
        create_subaddress_result: { subaddress: "84claimed", address_index: 11 },
        check_status_results: [ ready_status ]
      )

      with_stubbed_monero_service(service) do
        with_stubbed_signer("cafebabe") do
          post "/blind_tokens/session", as: :json
          assert_response :success
          session_id = response.parsed_body.fetch("payment_session_id")

          post "/blind_tokens/sign",
            params: {
              payment_session_id: session_id,
              blinded_message: "2a"
            },
            as: :json

          assert_response :success
          assert_equal "cafebabe", response.parsed_body.fetch("signed_message")

          post "/blind_tokens/sign",
            params: {
              payment_session_id: session_id,
              blinded_message: "2b"
            },
            as: :json

          assert_response :conflict
          assert_equal "payment_already_claimed", response.parsed_body.fetch("error")
        end
      end
    end
  end

  test "create payment session fails cleanly when the wallet is unreachable" do
    with_stubbed_redis do
      with_stubbed_monero_service(FailingMoneroService.new) do
        post "/blind_tokens/session", as: :json
      end

      assert_response :service_unavailable
      assert_equal "blind_payment_session_failed", response.parsed_body.fetch("error")
    end
  end

  test "status fails cleanly when the wallet can't be asked" do
    with_stubbed_redis do
      session_id = nil
      with_stubbed_monero_service(FakeMoneroService.new(create_subaddress_result: { subaddress: "84down", address_index: 2 })) do
        post "/blind_tokens/session", as: :json
        session_id = response.parsed_body.fetch("payment_session_id")
      end

      with_stubbed_monero_service(FailingMoneroService.new) do
        post "/blind_tokens/status", params: { payment_session_id: session_id }, as: :json
      end

      assert_response :service_unavailable
      assert_equal "blind_status_unavailable", response.parsed_body.fetch("error")
    end
  end

  test "sign for an unknown payment session is not found" do
    with_stubbed_redis do
      post "/blind_tokens/sign", params: { payment_session_id: "missing", blinded_message: "2a" }, as: :json

      assert_response :not_found
      assert_equal "payment_session_not_found", response.parsed_body.fetch("error")
    end
  end

  test "sign refuses when another claim on the payment lands first" do
    with_stubbed_redis(RacingRedis.new) do
      with_ready_payment_session do |session_id|
        with_stubbed_signer("cafebabe") do
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: "2a" }, as: :json
        end
      end
    end

    assert_response :conflict
    assert_equal "payment_already_claimed", response.parsed_body.fetch("error")
  end

  test "sign returns the signature when a racing claim used the same blinded message" do
    with_stubbed_redis(RacingRedis.new(blinded_message: "2a")) do
      with_ready_payment_session do |session_id|
        with_stubbed_signer("cafebabe") do
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: "2a" }, as: :json
        end
      end
    end

    assert_response :success
    assert_equal "cafebabe", response.parsed_body.fetch("signed_message")
  end

  test "the claim keeps neither the blinded message nor the signature" do
    redis = FakeRedis.new
    blinded_hex, = blind(CredentialsHelper.blind_token_key, Random.bytes(32))

    with_stubbed_redis(redis) do
      with_blind_token_key do
        with_ready_payment_session do |session_id|
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: blinded_hex }, as: :json
        end
      end
    end

    assert_response :success
    signed_hex = response.parsed_body.fetch("signed_message")
    assert_equal [ { "blinded_message_sha256" => Digest::SHA256.hexdigest(blinded_hex) } ], redis.claims
    refute_includes redis.claims.to_json, signed_hex
    refute_includes redis.claims.to_json, blinded_hex
  end

  test "a claim stored before the digest still accepts its own blinded message" do
    redis = FakeRedis.new

    with_stubbed_redis(redis) do
      with_ready_payment_session do |session_id|
        with_stubbed_signer("cafebabe") do
          claim_key = "blind:subaddress:spent:#{Digest::SHA256.hexdigest("84ready")}"
          redis.set(claim_key, { blinded_message: "2a", signed_message: "cafebabe", signed_at: 0 }.to_json)

          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: "2a" }, as: :json
          assert_response :success
          assert_equal "cafebabe", response.parsed_body.fetch("signed_message")

          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: "2b" }, as: :json
          assert_response :conflict
        end
      end
    end
  end

  test "status for an unknown payment session is not found" do
    with_stubbed_redis do
      post "/blind_tokens/status", params: { payment_session_id: "missing" }, as: :json

      assert_response :not_found
      assert_equal "payment_session_not_found", response.parsed_body.fetch("error")
    end
  end

  test "public key returns the signing key's modulus and exponent" do
    key = CredentialsHelper.blind_token_key

    with_blind_token_key do
      get "/blind_tokens/public_key", as: :json
    end

    assert_response :success
    assert_equal key.n.to_i, response.parsed_body.fetch("modulus_hex").to_i(16)
    assert_equal key.e.to_i, response.parsed_body.fetch("exponent_hex").to_i(16)
    assert_equal Nullroom::Config::DONATION_AMOUNT_PICONERO, response.parsed_body.fetch("amount_piconero")
  end

  test "public key is unavailable without a signing key" do
    BlindTokenKey.reset!
    get "/blind_tokens/public_key", as: :json

    assert_response :service_unavailable
    assert_equal "blind_key_unavailable", response.parsed_body.fetch("error")
  end

  test "a paid session gets a blind signature that unblinds to a token verify accepts" do
    key = CredentialsHelper.blind_token_key
    message = Random.bytes(32)
    blinded_hex, unblind = blind(key, message)

    with_stubbed_redis do
      with_blind_token_key do
        with_ready_payment_session do |session_id|
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: blinded_hex }, as: :json
          assert_response :success
          signature_hex = unblind.call(response.parsed_body.fetch("signed_message"))

          assert key.public_key.verify_pss("SHA384", [ signature_hex ].pack("H*"), message, salt_length: 0, mgf1_hash: "SHA384"),
            "the unblinded signature is a standard RSA-PSS signature"

          post "/blind_tokens/verify", params: { message: message.unpack1("H*"), signature: signature_hex }, as: :json
          assert_response :success
          assert_equal true, response.parsed_body.fetch("valid")
        end
      end
    end
  end

  test "signing the same blinded message again returns the same signature" do
    blinded_hex, = blind(CredentialsHelper.blind_token_key, Random.bytes(32))

    with_stubbed_redis do
      with_blind_token_key do
        with_ready_payment_session do |session_id|
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: blinded_hex }, as: :json
          first = response.parsed_body.fetch("signed_message")
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: blinded_hex }, as: :json

          assert_response :success
          assert_equal first, response.parsed_body.fetch("signed_message")
        end
      end
    end
  end

  test "sign rejects a blinded message that isn't below the modulus" do
    key = CredentialsHelper.blind_token_key

    with_stubbed_redis do
      with_blind_token_key do
        with_ready_payment_session do |session_id|
          post "/blind_tokens/sign", params: { payment_session_id: session_id, blinded_message: key.n.to_s(16) }, as: :json
        end
      end
    end

    assert_response :unprocessable_entity
    assert_equal "blind_signing_failed", response.parsed_body.fetch("error")
  end

  test "sign requires a blinded message" do
    with_stubbed_redis do
      with_ready_payment_session do |session_id|
        post "/blind_tokens/sign", params: { payment_session_id: session_id }, as: :json
      end
    end

    assert_response :unprocessable_entity
    assert_equal "missing_blinded_message", response.parsed_body.fetch("error")
  end

  test "verify rejects a token forged without the key" do
    key = CredentialsHelper.blind_token_key
    n = key.n.to_i
    s = SecureRandom.random_number(n)

    with_blind_token_key do
      post "/blind_tokens/verify", params: { message: s.pow(key.e.to_i, n).to_s(16), signature: s.to_s(16) }, as: :json
    end

    assert_response :success
    assert_equal false, response.parsed_body.fetch("valid")
  end

  test "verify requires both token parts" do
    post "/blind_tokens/verify", params: { message: "aa" }, as: :json

    assert_response :unprocessable_entity
    assert_equal "missing_token_parts", response.parsed_body.fetch("error")
  end

  test "verify fails cleanly without a signing key" do
    BlindTokenKey.reset!
    post "/blind_tokens/verify", params: { message: "aa", signature: "bb" }, as: :json

    assert_response :unprocessable_entity
    assert_equal "verification_failed", response.parsed_body.fetch("error")
  end

  test "status finds a payment session only by the id it is sent" do
    with_stubbed_redis do
      with_ready_payment_session do
        post "/blind_tokens/status", as: :json

        assert_response :not_found
      end
    end
  end

  test "status and sign ignore a payment session id in the query string" do
    with_stubbed_redis do
      with_ready_payment_session do |session_id|
        post "/blind_tokens/status?payment_session_id=#{session_id}", as: :json
        assert_response :not_found

        post "/blind_tokens/sign?payment_session_id=#{session_id}", params: { blinded_message: "2a" }, as: :json
        assert_response :not_found
      end
    end
  end

  test "the donation flow sets no cookie" do
    with_forgery_protection do
      with_stubbed_redis do
        with_ready_payment_session(headers: { "Sec-Fetch-Site" => "same-origin" }) do |session_id|
          assert_nil response.headers["Set-Cookie"]

          post "/blind_tokens/status", params: { payment_session_id: session_id }, headers: { "Sec-Fetch-Site" => "same-origin" }, as: :json
          assert_response :success
          assert_nil response.headers["Set-Cookie"]
        end
      end
    end
  end

  private

  # Blinds a message as the browser does (RFC 9474): the PSS encoding of the
  # message, times r^e. Returns the blinded hex and a lambda that unblinds the
  # server's answer into the token signature.
  def blind(key, message)
    n = key.n.to_i
    e = key.e.to_i
    size = key.n.num_bytes
    # A deterministic PSS signature raised to e is the encoded message.
    encoded = key.sign_pss("SHA384", message, salt_length: 0, mgf1_hash: "SHA384").unpack1("H*").to_i(16).pow(e, n)
    r = SecureRandom.random_number(n - 2) + 2
    r = SecureRandom.random_number(n - 2) + 2 until r.gcd(n) == 1
    r_inverse = OpenSSL::BN.new(r).mod_inverse(n).to_i

    unblind = ->(signed_hex) { (signed_hex.to_i(16) * r_inverse % n).to_s(16).rjust(size * 2, "0") }
    [ (encoded * r.pow(e, n) % n).to_s(16), unblind ]
  end

  # Yields the id of a payment session the wallet reports as paid and confirmed.
  def with_ready_payment_session(headers: {})
    service = FakeMoneroService.new(
      create_subaddress_result: { subaddress: "84ready", address_index: 21 },
      check_status_results: [ {
        total_received_piconero: Nullroom::Config::DONATION_AMOUNT_PICONERO,
        pending_amount_piconero: 0,
        max_confirmations: Nullroom::Config::DONATION_CONFIRMATIONS_REQUIRED,
        paid: true
      } ]
    )

    with_stubbed_monero_service(service) do
      post "/blind_tokens/session", headers: headers, as: :json
      yield response.parsed_body.fetch("payment_session_id")
    end
  end

  def with_stubbed_redis(redis = FakeRedis.new)
    original = REDIS
    Object.send(:remove_const, :REDIS)
    Object.const_set(:REDIS, redis)
    yield
  ensure
    Object.send(:remove_const, :REDIS)
    Object.const_set(:REDIS, original)
  end

  def with_stubbed_monero_service(service)
    singleton = MoneroPaymentService.singleton_class
    original_new = MoneroPaymentService.method(:new)
    singleton.define_method(:new) { service }
    yield
  ensure
    singleton.define_method(:new) do |*args, **kwargs, &block|
      original_new.call(*args, **kwargs, &block)
    end
  end

  def with_stubbed_signer(signature)
    original_sign_method = BlindTokensController.instance_method(:sign_blinded_message_hex)
    BlindTokensController.define_method(:sign_blinded_message_hex) { |_blinded_message_hex| signature }
    yield
  ensure
    BlindTokensController.define_method(:sign_blinded_message_hex, original_sign_method)
  end

  class FakeRedis
    def initialize
      @store = {}
    end

    def setex(key, _ttl, value)
      @store[key] = value
      "OK"
    end

    def get(key)
      @store[key]
    end

    def claims
      @store.select { |key, _| key.start_with?("blind:subaddress:spent:") }.values.map { |raw| JSON.parse(raw) }
    end

    def set(key, value, nx: false, ex: nil)
      _ = ex
      return false if nx && @store.key?(key)

      @store[key] = value
      "OK"
    end
  end

  # Another request claims the payment between this one's check and its claim.
  class RacingRedis < FakeRedis
    def initialize(blinded_message: "2b")
      super()
      @blinded_message = blinded_message
    end

    def set(key, value, nx: false, ex: nil)
      if nx && key.start_with?("blind:subaddress:spent:") && !@raced
        @raced = true
        super(key, { blinded_message_sha256: Digest::SHA256.hexdigest(@blinded_message) }.to_json)
        return false
      end

      super
    end
  end

  class FailingMoneroService
    def create_subaddress(account_index: 0)
      raise "wallet unreachable"
    end

    def check_status(address_index:, min_amount_piconero:)
      raise "wallet unreachable"
    end
  end

  class FakeMoneroService
    def initialize(create_subaddress_result:, check_status_results: [])
      @create_subaddress_result = create_subaddress_result
      @check_status_results = check_status_results.dup
      @last_check_status_result = @check_status_results.last || {
        total_received_piconero: 0,
        pending_amount_piconero: 0,
        max_confirmations: 0,
        paid: false
      }
    end

    def create_subaddress(account_index: 0)
      _ = account_index
      @create_subaddress_result
    end

    def check_status(address_index:, min_amount_piconero:)
      _ = address_index
      _ = min_amount_piconero
      result = @check_status_results.shift || @last_check_status_result
      @last_check_status_result = result
      result
    end
  end
end
