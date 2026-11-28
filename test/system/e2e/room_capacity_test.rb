require "e2e_test_case"

class RoomCapacityTest < E2ETestCase
  test "a third browser is turned away and the first two keep chatting" do
    room_url = create_room
    connect_guest(room_url)

    using_session(:third) do
      visit room_url
      assert_text "Room is full or unavailable", wait: CONNECT_WAIT
      assert_selector STATUS, text: "NEGOTIATING"
      assert_selector "#{MESSAGE_INPUT}[disabled]"
    end

    message = "still here #{SecureRandom.hex(4)}"
    send_chat(message)
    using_session(:guest) { assert_received(message) }
  end

  test "a browser with the room ID but the wrong key never gets a secure session" do
    skip "Fails until audit finding M5 is fixed: the PQ key confirmation is not bound to the room key"

    room_url = create_room
    room_path = URI(room_url).path

    using_session(:intruder) do
      visit "#{room_path}##{random_room_key}"
      assert_selector STATUS, text: "NEGOTIATING"
    end

    # Wait until the host settles: it either reports a secure session or shows an error.
    page.document.synchronize(CONNECT_WAIT) do
      next if page.has_selector?(STATUS, text: "SECURE", wait: 0) || page.has_selector?(ERROR_TOAST, wait: 0)
      raise Capybara::ElementNotFound, "the host neither connected nor showed an error"
    end

    assert_no_selector STATUS, text: "SECURE", wait: 0
    assert_selector "#{MESSAGE_INPUT}[disabled]"
    using_session(:intruder) do
      assert_no_selector STATUS, text: "SECURE", wait: 0
      assert_selector "#{MESSAGE_INPUT}[disabled]"
    end
  end
end
