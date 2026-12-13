# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BookmarkletsHelper do
  it "minifies the Songsterr bookmarklet into a javascript: URL calling it with the app URL, escaping what browsers would decode" do
    url = helper.songsterr_bookmarklet('https://tabby.example/s/songsterr?a=1%2F')
    expect(url).to start_with 'javascript:!function('
    expect(url).to include '("https://tabby.example/s/songsterr?a=1%252F")'
    expect(url).to include '%23songsterr='
    expect(url).not_to include("\n", '#', 'export', BookmarkletsHelper::URL_PLACEHOLDER)
    expect(url.size).to be < 1500
  end
end
