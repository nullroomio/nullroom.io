require "openssl"

# Turns a client IP into an HMAC, so Redis never holds the address itself. A plain
# hash would not do: every IPv4 address can be hashed and compared in seconds.
#
# The key is random, stays in this process's memory and is replaced every hour, so
# older counters can't be traced back to an IP. It changes on the hour, where a
# throttle window also ends, so no count is lost: keep throttle periods to divisors
# of an hour. Each process has its own key, so with several Puma workers each would
# count separately.
class RateLimitIpHasher
  ROTATION_SECONDS = 3600

  def initialize
    @mutex = Mutex.new
  end

  def call(ip)
    OpenSSL::HMAC.hexdigest("SHA256", current_key, ip)
  end

  private

  def current_key
    hour = Time.now.to_i / ROTATION_SECONDS

    @mutex.synchronize do
      if @hour != hour
        @hour = hour
        @key = SecureRandom.bytes(32)
      end
      @key
    end
  end
end

class Rack::Attack
  self.cache.store = if Rails.env.test?
    ActiveSupport::Cache::MemoryStore.new
  else
    ActiveSupport::Cache::RedisCacheStore.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0"))
  end

  # Applies to every throttle below, so each can return the plain `req.ip`.
  self.throttle_discriminator_normalizer = RateLimitIpHasher.new

  throttle("rooms/create", limit: 5, period: 60.seconds) do |req|
    req.ip if req.post? && req.path == "/rooms"
  end

  throttle("blind_tokens/session", limit: 3, period: 60.seconds) do |req|
    req.ip if req.post? && req.path == "/blind_tokens/session"
  end

  throttle("landing_page", limit: 60, period: 60.seconds) do |req|
    req.ip if req.get? && req.path == "/"
  end

  throttle("health", limit: 5, period: 60.seconds) do |req|
    req.ip if req.get? && req.path == "/up"
  end

  # A page view is two requests (shell + checks frame), and the frame reloads every minute.
  throttle("status", limit: 20, period: 60.seconds) do |req|
    req.ip if req.get? && [ "/status", "/status.json", "/status/checks" ].include?(req.path)
  end

  self.throttled_responder = lambda do |request|
    match_data = request.env["rack.attack.match_data"] || {}
    retry_after = match_data[:period].to_i

    [
      429,
      {
        "Content-Type" => "application/json",
        "Retry-After" => retry_after.to_s
      },
      [ { error: "Rate limit exceeded. Try again later." }.to_json ]
    ]
  end
end
