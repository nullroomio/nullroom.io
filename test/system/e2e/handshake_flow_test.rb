require "e2e_test_case"

class HandshakeFlowTest < E2ETestCase
  test "a join code takes a second browser into the room, and works only once" do
    room_url = create_room

    click_on "Share via Code"
    phrase = find("[data-handshake-target='phraseText']", visible: true).text
    assert_match(/\A[a-z]+(-[a-z]+){3}\z/, phrase)

    handshake_key = "handshake:#{Digest::SHA256.hexdigest(phrase)}"
    assert_includes 1..180, REDIS.ttl(handshake_key)

    using_session(:guest) do
      redeem(phrase)
      assert_connected
      assert_equal room_url, current_url
    end
    assert_connected
    assert_not REDIS.exists?(handshake_key), "the code was not deleted after use"

    using_session(:late) do
      redeem(phrase)
      assert_text "Code not found or expired"
      assert_current_path root_path
    end
  end

  private

  def redeem(phrase)
    visit root_path
    click_on "Have a join code?"
    find("[data-handshake-target='joinInput']").set(phrase)
    click_on "Join"
  end
end
