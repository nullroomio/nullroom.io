require "e2e_test_case"

class FileTransferTest < E2ETestCase
  # Several 64 KiB chunks, with a partial last chunk.
  FILE_SIZE = 300_000

  test "files cross in both directions with identical bytes" do
    room_url = create_room
    connect_guest(room_url)
    record_object_urls
    using_session(:guest) { record_object_urls }

    Dir.mktmpdir do |dir|
      host_file = write_random_file(dir, "from-host.bin")
      guest_file = write_random_file(dir, "from-guest.bin")

      send_file(host_file)
      using_session(:guest) { assert_received_file(host_file) }

      using_session(:guest) { send_file(guest_file) }
      assert_received_file(guest_file)
    end
  end

  private

  def write_random_file(dir, name)
    path = File.join(dir, name)
    File.binwrite(path, SecureRandom.random_bytes(FILE_SIZE))
    path
  end

  def send_file(path)
    assert_selector "[data-room-target='fileZone']", visible: true
    attach_file(path, make_visible: true)
    sent = /#{Regexp.escape(File.basename(path))}\s+\(293\.0 KB\)\s+✓ sent/
    assert_selector "#{MESSAGES} > div.ml-8", text: sent, wait: CONNECT_WAIT
  end

  def assert_received_file(path)
    name = File.basename(path)
    link = find("#{MESSAGES} > div.mr-8 a[download='#{name}']", wait: CONNECT_WAIT)
    assert_match(/\Ablob:/, link[:href])
    assert_equal Digest::SHA256.file(path).hexdigest, sha256_of_object_url(link[:href])
  end
end
