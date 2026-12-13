# frozen_string_literal: true

module Songsterr
  # A Songsterr song as the user's browser exports it: its page's metadata and video sync points, read by the bookmarklet
  # (lib/songsterr/bookmarklet.js), and its tracks' parts, downloaded from Songsterr's CDN by Tabby's import page
  class Export
    attr_reader :page, :parts, :video_points

    def self.parse(json)
      data = JSON.parse(json)
      data.is_a?(Hash) or raise Error, "Invalid Songsterr export"
      new(page: Page.new(data['current']), parts: data['parts'], video_points: data['videoPoints'] || [])
    rescue JSON::ParserError => e
      raise Error, "Invalid Songsterr export: #{e.message}"
    end

    # One part per track, in the page's order
    def initialize(page:, parts:, video_points:)
      @page = page
      @parts = parts
      @video_points = video_points
      (parts.is_a?(Array) && parts.all?(Hash) && parts.size == page.tracks.size) or
        raise Error, "Songsterr export has #{Array(parts).size} parts for #{page.tracks.size} tracks"
      (video_points.is_a?(Array) && video_points.all? { it.is_a?(Hash) && it['points'].is_a?(Array) }) or
        raise Error, "Invalid Songsterr video points"
    end

    def as_json(*) = { 'current' => page.metadata, 'parts' => parts, 'videoPoints' => video_points }

    # The sync points of one of the page's videos, matched by Songsterr ID since a YouTube video can be listed more than once (e.g.
    # as both the original and an alternative), synced separately
    def video_points_for(video)
      points = video_points.find { it['id'] == video.fetch('id') }
      points or raise Error, "No sync points found for video #{video['videoId']}"
      points.fetch('points')
    end
  end
end
