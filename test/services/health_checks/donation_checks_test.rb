# frozen_string_literal: true

require "test_helper"
require_relative "../../support/credentials_helper"

# The status page checks for the donation flow, the Cloudflare relay and the
# integrity manifest.
class HealthChecks::DonationChecksTest < ActiveSupport::TestCase
  include CredentialsHelper

  test "blind token key check is ok when the key loads" do
    with_blind_token_key do
      assert_equal "ok", HealthChecks::BlindTokenKeyCheck.new.run.status
    end
  end

  test "blind token key check is down without a key" do
    BlindTokenKey.reset!

    assert_equal "key_unavailable", HealthChecks::BlindTokenKeyCheck.new.run.reason
  end

  test "Monero RPC check is ok when the wallet reports a height" do
    with_new(MoneroPaymentService, wallet(height: 3_100_000)) do
      assert_equal "ok", HealthChecks::MoneroRpcCheck.new.run.status
    end
  end

  test "Monero RPC check is down while the wallet has no height" do
    with_new(MoneroPaymentService, wallet(height: 0)) do
      assert_equal "wallet_not_synced", HealthChecks::MoneroRpcCheck.new.run.reason
    end
  end

  test "Monero RPC check is down when the wallet can't be configured or reached" do
    assert_equal "rpc_error", HealthChecks::MoneroRpcCheck.new.run.reason
  end

  test "Monero RPC check allows Tor time to answer" do
    assert_equal 15, HealthChecks::MoneroRpcCheck.new.timeout
  end

  test "Cloudflare TURN check is ok when a relay server has credentials" do
    with_new(CloudflareTurnService, ice_servers([ { "urls" => [ "stun:x" ] }, { "urls" => [ "turns:x:443" ], "username" => "u" } ])) do
      assert_equal "ok", HealthChecks::CloudflareTurnCheck.new.run.status
    end
  end

  test "Cloudflare TURN check is down when no server can relay" do
    with_new(CloudflareTurnService, ice_servers([ { "urls" => [ "stun:x" ] } ])) do
      assert_equal "no_relay_servers", HealthChecks::CloudflareTurnCheck.new.run.reason
    end
  end

  test "Cloudflare TURN check is down when the provider fails" do
    assert_equal "provider_error", HealthChecks::CloudflareTurnCheck.new.run.reason
  end

  test "integrity manifest check follows the manifest" do
    IntegrityHelper.class_variable_set(:@@integrity_manifest, '{"application.js":{}}')
    assert_equal "ok", HealthChecks::IntegrityManifestCheck.new.run.status

    IntegrityHelper.class_variable_set(:@@integrity_manifest, "{}")
    assert_equal "manifest_missing", HealthChecks::IntegrityManifestCheck.new.run.reason
  ensure
    IntegrityHelper.class_variable_set(:@@integrity_manifest, nil)
  end

  private

  def wallet(height:)
    Object.new.tap { |service| service.define_singleton_method(:wallet_height) { height } }
  end

  def ice_servers(servers)
    Object.new.tap { |service| service.define_singleton_method(:generate_ice_servers) { |ttl:| servers } }
  end

  def with_new(klass, instance)
    klass.singleton_class.define_method(:new) { instance }
    yield
  ensure
    klass.singleton_class.remove_method(:new)
  end
end
