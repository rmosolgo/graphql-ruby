# frozen_string_literal: true
require "test_helper"

# Chrome 158+ rejects `Storage.clearDataForOrigin` with `origin: "*"`, which Capybara 3.40's
# `ChromeDriver#reset!` sends after every test ("invalid argument: * is not a valid URL").
# Clear cookies for all origins and storage for the app server's origin instead.
# Remove this when Capybara ships a fix: https://github.com/teamcapybara/capybara/issues/2865
module ChromeStorageClearWorkaround
  private

  def execute_cdp(cmd, params = {})
    if cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"
      super("Network.clearBrowserCookies")
      server = Capybara.current_session.server
      origins = [Capybara.app_host, server && server.base_url].compact.uniq
      origins.each { |origin| super(cmd, params.merge(origin: origin)) }
      nil
    else
      super
    end
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageClearWorkaround)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1400]
end
