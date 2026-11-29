require "test_helper"
require_relative "../support/credentials_helper"

class MoneroPaymentServiceTest < ActiveSupport::TestCase
  include CredentialsHelper

  MONERO = { monero: { rpc_url: "http://wallet.example:18083/json_rpc", rpc_username: "u", rpc_password: "p" } }.freeze

  teardown do
    ENV.delete("NULLROOM_MONERO_TOR_SOCKS_HOST")
    ENV.delete("NULLROOM_MONERO_TOR_SOCKS_PORT")
  end

  test "raises without wallet RPC credentials" do
    assert_raises(RuntimeError, match: /not configured/) { MoneroPaymentService.new }
  end

  test "builds the RPC client from credentials" do
    client = with_credentials(MONERO) { MoneroPaymentService.new }.instance_variable_get(:@client)

    assert_equal [ "http://wallet.example:18083/json_rpc", "u", "p", "nullroom-tor", 9150 ],
      %i[@url @username @password @tor_socks_host @tor_socks_port].map { |name| client.instance_variable_get(name) }
  end

  test "Tor proxy settings come from credentials, then the environment, then defaults" do
    assert_equal [ "nullroom-tor", 9150 ], [ MoneroPaymentService.tor_socks_host, MoneroPaymentService.tor_socks_port ]

    ENV["NULLROOM_MONERO_TOR_SOCKS_HOST"] = "tor.internal"
    ENV["NULLROOM_MONERO_TOR_SOCKS_PORT"] = "9050"
    assert_equal [ "tor.internal", 9050 ], [ MoneroPaymentService.tor_socks_host, MoneroPaymentService.tor_socks_port ]

    with_credentials({ monero: { tor_socks_host: "tor.cred", tor_socks_port: "9999" } }) do
      assert_equal [ "tor.cred", 9999 ], [ MoneroPaymentService.tor_socks_host, MoneroPaymentService.tor_socks_port ]
    end
  end

  test "an invalid Tor port becomes 0, which the client refuses for onion hosts" do
    ENV["NULLROOM_MONERO_TOR_SOCKS_PORT"] = "not-a-port"

    assert_equal 0, MoneroPaymentService.tor_socks_port
  end

  test "wallet_height returns the wallet's block height" do
    service = service_answering("get_height" => { "height" => 3_100_000 })

    assert_equal 3_100_000, service.wallet_height
  end

  test "check_status counts a transfer not yet in a block as unconfirmed" do
    service = service_answering(
      "incoming_transfers:all" => { "transfers" => [ { "subaddr_index" => { "minor" => 4 }, "amount" => 500, "block_height" => 0 } ] },
      "incoming_transfers:pending" => {},
      "get_height" => { "height" => 1000 }
    )

    result = service.check_status(address_index: 4, min_amount_piconero: 500)

    assert_equal 0, result.fetch(:max_confirmations)
    assert_equal true, result.fetch(:paid)
  end

  test "check_status passes on wallet errors other than an unsupported transfer type" do
    service = service_answering(
      "incoming_transfers:all" => { "transfers" => [] },
      "incoming_transfers:pending" => -> { raise "Monero RPC error: wallet busy" }
    )

    assert_raises(RuntimeError, match: /wallet busy/) { service.check_status(address_index: 1, min_amount_piconero: 1) }
  end

  test "create_subaddress returns mapped response keys" do
    service = MoneroPaymentService.allocate
    client = Object.new

    def client.call(method, params = {})
      raise "unexpected method" unless method == "create_address"
      raise "unexpected params" unless params == { account_index: 2 }

      { "address" => "84abc", "address_index" => 7 }
    end

    service.instance_variable_set(:@client, client)

    result = service.create_subaddress(account_index: 2)

    assert_equal({ subaddress: "84abc", address_index: 7 }, result)
  end

  test "check_status computes totals and paid status from available transfers" do
    service = MoneroPaymentService.allocate
    client = Object.new

    # wallet height 1000; block_heights 998 and 995 → confirmations 2 and 5
    def client.call(method, params = {})
      if method == "incoming_transfers" && params == { transfer_type: "all" }
        return {
          "transfers" => [
            { "subaddr_index" => { "major" => 0, "minor" => 11 }, "amount" => 200, "block_height" => 998 },
            { "subaddr_index" => { "major" => 0, "minor" => 11 }, "amount" => 300, "block_height" => 995 },
            { "subaddr_index" => { "major" => 0, "minor" => 99 }, "amount" => 999, "block_height" => 980 }
          ]
        }
      end

      if method == "incoming_transfers" && params == { transfer_type: "pending" }
        return {
          "transfers" => [
            { "subaddr_index" => { "major" => 0, "minor" => 11 }, "amount" => 120 },
            { "subaddr_index" => { "major" => 0, "minor" => 99 }, "amount" => 20 }
          ]
        }
      end

      if method == "get_height"
        return { "height" => 1000 }
      end

      raise "unexpected call: #{method} #{params.inspect}"
    end

    service.instance_variable_set(:@client, client)

    result = service.check_status(address_index: 11, min_amount_piconero: 500)

    assert_equal 500, result.fetch(:total_received_piconero)
    assert_equal 120, result.fetch(:pending_amount_piconero)
    assert_equal 6, result.fetch(:max_confirmations)
    assert_equal true, result.fetch(:paid)
  end

  test "check_status falls back to unavailable when pending transfer type is unsupported" do
    service = MoneroPaymentService.allocate
    client = Object.new

    def client.call(method, params = {})
      if method == "incoming_transfers" && params == { transfer_type: "all" }
        return { "transfers" => [] }
      end

      if method == "incoming_transfers" && params == { transfer_type: "pending" }
        raise StandardError, "Transfer type must be one of: all, available, or unavailable"
      end

      if method == "incoming_transfers" && params == { transfer_type: "unavailable" }
        return { "transfers" => [ { "subaddr_index" => { "major" => 0, "minor" => 5 }, "amount" => 700 } ] }
      end

      if method == "get_height"
        return { "height" => 500 }
      end

      raise "unexpected call: #{method} #{params.inspect}"
    end

    service.instance_variable_set(:@client, client)

    result = service.check_status(address_index: 5, min_amount_piconero: 1_000)

    assert_equal 0, result.fetch(:total_received_piconero)
    assert_equal 700, result.fetch(:pending_amount_piconero)
    assert_equal false, result.fetch(:paid)
  end

  private

  # A service whose wallet answers `method` or `method:transfer_type` from the
  # hash. A lambda answer runs instead, to raise.
  def service_answering(answers)
    client = Object.new
    client.define_singleton_method(:call) do |method, params = {}|
      key = params[:transfer_type] ? "#{method}:#{params[:transfer_type]}" : method
      answer = answers.fetch(key) { raise "unexpected call: #{key}" }
      answer.respond_to?(:call) ? answer.call : answer
    end

    MoneroPaymentService.allocate.tap { |service| service.instance_variable_set(:@client, client) }
  end
end
