# frozen_string_literal: true

require "test_helper"

class HealthChecks::CheckTest < ActiveSupport::TestCase
  class RaisingCheck < HealthChecks::Check
    def initialize(error) = @error = error
    def call = raise(@error)
  end

  class SlowCheck < HealthChecks::Check
    def timeout = 0.01
    def call = sleep(1)
  end

  test "returns what the check returns" do
    check = Class.new(HealthChecks::Check) { def call = HealthChecks::Result.ok(latency_ms: 4) }.new

    assert_equal HealthChecks::Result.ok(latency_ms: 4), check.run
  end

  test "a check that runs past its timeout is down with timeout" do
    assert_equal "timeout", SlowCheck.new.run.reason
  end

  test "maps failures to reason codes without their messages" do
    {
      IO::TimeoutError.new("read timed out") => "timeout",
      SocketError.new("getaddrinfo: secret.internal") => "connect_failed",
      Errno::ECONNREFUSED.new => "connect_failed",
      OpenSSL::SSL::SSLError.new("certificate verify failed") => "tls_failed",
      ArgumentError.new("anything else") => "check_failed"
    }.each do |error, reason|
      result = RaisingCheck.new(error).run

      assert_equal [ "down", reason, {} ], [ result.status, result.reason, result.details ], error.class.name
    end
  end
end
