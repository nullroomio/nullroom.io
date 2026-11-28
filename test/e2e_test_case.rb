require "application_system_test_case"
require "base64"
require "digest"
require "json"

# Base class for tests that drive several real browsers through one room. Each
# Capybara session is its own headless Chrome. Signaling goes over ActionCable,
# the peers connect over WebRTC on host candidates (tests have no TURN servers),
# and the ML-KEM upgrade runs as it does in production.
class E2ETestCase < ApplicationSystemTestCase
  # WebRTC negotiation plus the post-quantum upgrade takes a few seconds.
  CONNECT_WAIT = 20

  STATUS = "[data-room-target='statusText']".freeze
  MESSAGE_INPUT = "[data-room-target='messageInput']".freeze
  MESSAGES = "[data-room-target='messagesContainer']".freeze
  ERROR_TOAST = "[data-room-target='errorToast']".freeze

  setup do
    # Every browser here is 127.0.0.1, and room creation is limited to 5 a minute per IP.
    Rack::Attack.reset!
    # The test cable adapter records every broadcast; start each test with none.
    ActionCable.server.pubsub.clear
  end

  private

  # Create a room from the landing page in the current session and return its
  # full URL, including the #key fragment.
  def create_room
    visit root_path
    click_on "Create Secure Room"
    assert_current_path(%r{\A/rooms/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z})
    assert_selector STATUS, text: "NEGOTIATING"

    url = current_url
    assert URI(url).fragment.present?, "room URL has no #key fragment"
    url
  end

  def room_id_from(url)
    URI(url).path.delete_prefix("/rooms/")
  end

  # Wait until this session's peer has finished the PQ upgrade and can chat.
  def assert_connected
    assert_selector STATUS, text: "DIRECT SECURE P2P", wait: CONNECT_WAIT
    assert_selector "#{MESSAGE_INPUT}:not([disabled])"
    assert_selector "[data-room-target='inviteSection']", visible: :hidden
  end

  # Open the room in a second browser and wait until both peers are connected.
  def connect_guest(room_url, session: :guest)
    using_session(session) do
      visit room_url
      assert_connected
    end
    assert_connected
  end

  def send_chat(text)
    input = find(MESSAGE_INPUT)
    input.set(text)
    input.send_keys(:enter)
    assert_selector "#{MESSAGES} > div.ml-8", text: text
  end

  def assert_received(text)
    assert_selector "#{MESSAGES} > div.mr-8", text: text, wait: CONNECT_WAIT
  end

  # A valid room key that is not the room's key: a Base64 AES-256-GCM JWK, the
  # same format the landing page generates.
  def random_room_key
    jwk = {
      alg: "A256GCM",
      ext: true,
      k: Base64.urlsafe_encode64(SecureRandom.random_bytes(32), padding: false),
      key_ops: %w[encrypt decrypt],
      kty: "oct"
    }
    Base64.strict_encode64(jwk.to_json)
  end

  # Everything the server relayed over ActionCable for this room, as one string.
  def signaling_traffic(room_id)
    ActionCable.server.pubsub.broadcasts("rooms:#{room_id}").join("\n")
  end

  # Keep every Blob the page turns into an object URL, so a test can read back
  # the bytes behind a download link. The CSP has no blob: in connect-src, so
  # the page can't fetch() its own blob URLs.
  def record_object_urls
    execute_script(<<~JS)
      if (!window.__e2eBlobs) {
        window.__e2eBlobs = {}
        const create = URL.createObjectURL.bind(URL)
        URL.createObjectURL = (blob) => {
          const url = create(blob)
          window.__e2eBlobs[url] = blob
          return url
        }
      }
    JS
  end

  # SHA-256 (hex) of the Blob behind a recorded object URL.
  def sha256_of_object_url(url)
    evaluate_async_script(<<~JS, url)
      const [url, done] = [arguments[0], arguments[arguments.length - 1]]
      const blob = window.__e2eBlobs && window.__e2eBlobs[url]
      if (!blob) { done(null); return }
      blob.arrayBuffer()
        .then((buffer) => crypto.subtle.digest("SHA-256", buffer))
        .then((hash) => done(Array.from(new Uint8Array(hash), (b) => b.toString(16).padStart(2, "0")).join("")))
        .catch((error) => done(`error: ${error}`))
    JS
  end
end
