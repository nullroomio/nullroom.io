require "e2e_test_case"

class RoomFlowTest < E2ETestCase
  test "two peers connect, upgrade to post-quantum keys and chat both ways" do
    room_url = create_room
    connect_guest(room_url)

    host_message = "hello from host #{SecureRandom.hex(4)}"
    guest_message = "hello from guest #{SecureRandom.hex(4)}"

    send_chat(host_message)
    using_session(:guest) do
      assert_received(host_message)
      send_chat(guest_message)
    end
    assert_received(guest_message)

    # Messages travel over the data channel; the signaling relay never sees them.
    traffic = signaling_traffic(room_id_from(room_url))
    assert_includes traffic, "peer_ready"
    assert_not_includes traffic, host_message
    assert_not_includes traffic, guest_message
  end

  test "when one peer leaves, the other sees the room terminated and its messages cleared" do
    room_url = create_room
    connect_guest(room_url)

    message = "about to vanish #{SecureRandom.hex(4)}"
    send_chat(message)
    using_session(:guest) { assert_received(message) }

    using_session(:guest) { visit "about:blank" }

    assert_text "Room Terminated", wait: CONNECT_WAIT
    assert_no_text message
    assert_selector "#{MESSAGE_INPUT}[disabled]"
  end
end
