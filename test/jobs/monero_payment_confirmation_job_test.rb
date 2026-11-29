# frozen_string_literal: true

require "test_helper"

class MoneroPaymentConfirmationJobTest < ActiveJob::TestCase
  class FakeMoneroService
    def initialize(status = nil, &block)
      @status = status
      @block = block
    end

    def check_status(address_index:, min_amount_piconero:)
      @block ? @block.call : @status
    end
  end

  setup do
    @session_id = SecureRandom.hex(8)
    @key = "blind:payment_session:#{@session_id}"
    REDIS.set(@key, {
      "payment_session_id" => @session_id,
      "address_index" => 3,
      "amount_piconero" => 1_000,
      "required_confirmations" => 10,
      "status" => "waiting"
    }.to_json)
  end

  teardown do
    REDIS.del(@key)
  end

  test "marks a paid and confirmed session ready" do
    with_monero(FakeMoneroService.new(paid: true, max_confirmations: 10, total_received_piconero: 1_000, pending_amount_piconero: 0)) do
      MoneroPaymentConfirmationJob.perform_now(@session_id)
    end

    session = JSON.parse(REDIS.get(@key))
    assert_equal [ "ready", 10, 1_000, 0 ], session.values_at("status", "confirmations", "received_piconero", "pending_piconero")
    assert_operator REDIS.ttl(@key), :>, 0
  end

  test "walks the statuses as the payment arrives" do
    {
      "waiting" => { paid: false, max_confirmations: 0, total_received_piconero: 0, pending_amount_piconero: 999 },
      "detected" => { paid: false, max_confirmations: 0, total_received_piconero: 0, pending_amount_piconero: 1_000 },
      "confirming" => { paid: true, max_confirmations: 9, total_received_piconero: 1_000, pending_amount_piconero: 0 }
    }.each do |expected, status|
      with_monero(FakeMoneroService.new(status)) { MoneroPaymentConfirmationJob.perform_now(@session_id) }

      assert_equal expected, JSON.parse(REDIS.get(@key)).fetch("status")
    end
  end

  test "does nothing for an expired session" do
    REDIS.del(@key)

    with_monero(FakeMoneroService.new { flunk "the wallet was asked about a missing session" }) do
      MoneroPaymentConfirmationJob.perform_now(@session_id)
    end

    assert_nil REDIS.get(@key)
  end

  test "leaves the session as it was when the wallet fails" do
    with_monero(FakeMoneroService.new { raise "wallet unreachable" }) do
      MoneroPaymentConfirmationJob.perform_now(@session_id)
    end

    assert_equal "waiting", JSON.parse(REDIS.get(@key)).fetch("status")
  end

  private

  def with_monero(service)
    MoneroPaymentService.singleton_class.define_method(:new) { service }
    yield
  ensure
    MoneroPaymentService.singleton_class.remove_method(:new)
  end
end
