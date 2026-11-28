require "test_helper"
require "capybara/rails"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # Chrome 158 rejects the Storage.clearDataForOrigin call (origin "*") that
  # Capybara 3.40.0 makes in reset!, so every test errors in teardown. Pin
  # Chrome for Testing 156 (Selenium Manager downloads it) until Capybara
  # ships a fix. Set through the environment because Rails resolves the
  # browser before the driven_by block runs.
  ENV["SE_BROWSER_VERSION"] ||= "156"

  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ] do |options|
    # The E2E tests connect two Chromes over WebRTC on host candidates. Chrome
    # hides those behind mDNS .local names by default, and resolving them
    # needs multicast, which CI runners may not have. Use the real IPs instead.
    options.add_argument("--disable-features=WebRtcHideLocalIpsWithMdns")
  end
end
