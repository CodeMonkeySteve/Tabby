# frozen_string_literal: true

# A Songsterr song exported by the user's browser (see Songsterr::Export).  Tabby never requests Songsterr itself, which declines
# automated access.
module Songsterr
  class Error < StandardError; end
end

require 'songsterr/page'
require 'songsterr/export'
require 'songsterr/sync_points'
require 'songsterr/you_tube'
