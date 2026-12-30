require "test_helper"

class RackAttackTest < ActionDispatch::IntegrationTest
  parallelize(workers: 1)

  setup do
    Rack::Attack.cache.store.clear
  end

  teardown do
    Rack::Attack.cache.store.clear
  end

  test "limits room creation to five requests per minute per ip" do
    with_stubbed_redis do
      with_stubbed_turn_service do
        5.times do
          post "/rooms", as: :json
          assert_response :success
        end

        post "/rooms", as: :json

        assert_response :too_many_requests
        assert_equal "Rate limit exceeded. Try again later.", response.parsed_body.fetch("error")
        assert_equal "60", response.headers["Retry-After"]
      end
    end
  end

  test "limits blind token session creation to three requests per minute per ip" do
    with_stubbed_redis do
      with_stubbed_monero_service do
        3.times do
          post "/blind_tokens/session", as: :json
          assert_response :success
        end

        post "/blind_tokens/session", as: :json

        assert_response :too_many_requests
        assert_equal "Rate limit exceeded. Try again later.", response.parsed_body.fetch("error")
        assert_equal "60", response.headers["Retry-After"]
      end
    end
  end

  test "limits landing page requests to sixty per minute per ip" do
    60.times do
      get "/"
      assert_response :success
    end

    get "/"

    assert_response :too_many_requests
    assert_equal "Rate limit exceeded. Try again later.", response.parsed_body.fetch("error")
    assert_equal "application/json", response.headers["Content-Type"]
    assert_equal "60", response.headers["Retry-After"]
  end

  test "limits health checks to five requests per minute per ip" do
    with_stubbed_redis do
      5.times do
        get "/up", as: :json
        assert_response :success
      end

      get "/up", as: :json

      assert_response :too_many_requests
      assert_equal "Rate limit exceeded. Try again later.", response.parsed_body.fetch("error")
      assert_equal "application/json", response.headers["Content-Type"]
      assert_equal "60", response.headers["Retry-After"]
    end
  end

  test "stores an HMAC of the ip, never the ip itself" do
    get "/", env: { "REMOTE_ADDR" => "203.0.113.7" }

    assert_equal 1, stored_keys.size
    assert_match(/:landing_page:\h{64}\z/, stored_keys.first)
    assert_not_includes stored_keys.first, "203.0.113.7"
  end

  test "counts each ip separately" do
    2.times { get "/", env: { "REMOTE_ADDR" => "203.0.113.7" } }
    get "/", env: { "REMOTE_ADDR" => "203.0.113.8" }

    assert_equal 2, stored_keys.size
  end

  test "ip hash is stable within the hour and changes with the next one" do
    hasher = RateLimitIpHasher.new

    travel_to Time.utc(2026, 1, 1, 10, 0, 0)
    first = hasher.call("203.0.113.7")
    travel_to Time.utc(2026, 1, 1, 10, 59, 59)
    assert_equal first, hasher.call("203.0.113.7")
    travel_to Time.utc(2026, 1, 1, 11, 0, 0)
    assert_not_equal first, hasher.call("203.0.113.7")
  end

  test "ip hash differs between processes" do
    assert_not_equal RateLimitIpHasher.new.call("203.0.113.7"), RateLimitIpHasher.new.call("203.0.113.7")
  end

  test "every throttle period divides the key rotation" do
    Rack::Attack.throttles.each_value do |throttle|
      assert_equal 0, RateLimitIpHasher::ROTATION_SECONDS % throttle.period, throttle.name
    end
  end

  private

  # MemoryStore has no public way to list its keys.
  def stored_keys
    Rack::Attack.cache.store.instance_variable_get(:@data).keys
  end

  def with_stubbed_redis
    original = REDIS
    Object.send(:remove_const, :REDIS)
    Object.const_set(:REDIS, FakeRedis.new)
    yield
  ensure
    Object.send(:remove_const, :REDIS)
    Object.const_set(:REDIS, original)
  end

  def with_stubbed_turn_service
    fake_service = Class.new do
      def generate_ice_servers
        []
      end
    end.new

    original_new = CoturnService.method(:new)
    CoturnService.singleton_class.define_method(:new) { fake_service }
    yield
  ensure
    CoturnService.singleton_class.define_method(:new) do |*args, **kwargs, &block|
      original_new.call(*args, **kwargs, &block)
    end
  end

  def with_stubbed_monero_service
    fake_service = Class.new do
      def create_subaddress(account_index: 0)
        _ = account_index
        { subaddress: "84stub", address_index: 7 }
      end
    end.new

    original_new = MoneroPaymentService.method(:new)
    MoneroPaymentService.singleton_class.define_method(:new) { fake_service }
    yield
  ensure
    MoneroPaymentService.singleton_class.define_method(:new) do |*args, **kwargs, &block|
      original_new.call(*args, **kwargs, &block)
    end
  end

  class FakeRedis
    def initialize
      @store = {}
    end

    def set(key, value, ex: nil)
      _ = ex
      @store[key] = value
      "OK"
    end

    def setex(key, _ttl, value)
      @store[key] = value
      "OK"
    end

    def del(key)
      @store.delete(key) ? 1 : 0
    end
  end
end
