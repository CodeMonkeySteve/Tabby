# frozen_string_literal: true

module ApplicationHelper
  SOURCE_BADGE_CLASSES = {
    'songsterr' => 'songsterr-badge',
    'video_tab' => 'text-bg-primary',
    'transcription' => 'text-bg-info',
  }.freeze

  def nav_link(path, name = nil, &)
    name ||= capture(&)
    a_opts = { class: ['nav-link'], 'data-turbo-frame': '_top' }
    current_page?(path) and a_opts[:class] << 'active'
    content_tag :li, link_to(name, path, a_opts), class: 'nav-item'
  end

  # e.g. "1h 5m", "12m", or "45s"
  def practice_time(seconds)
    hours, minutes = (seconds.to_i / 60).divmod(60)
    if hours.positive? then "#{hours}h #{minutes}m"
    elsif minutes.positive? then "#{minutes}m"
    else "#{seconds.to_i}s"
    end
  end

  # Attributes of a song's playlist menu icon, highlighted if it's in a playlist
  def playlist_icon_attributes(song, playlists)
    { class: playlists.any? { it.song_ids.include?(song.id) } ? 'playlist-icon in-playlist' : 'playlist-icon',
      data: { song: song.id } }
  end

  # A badge naming where an imported song came from, which tells it from songs with the same title and artist; none for uploads
  def song_source_badge(song)
    badge_class = SOURCE_BADGE_CLASSES[song.source.to_s] or return
    tag.span(song.source_text, class: ['badge', 'source-badge', badge_class])
  end

  # The state of a Songsterr search match's card, from the library's song for it (if any) and the song's Songsterr import
  def songsterr_import_state(song, analysis)
    if analysis&.in_progress? then :importing
    elsif song&.score then :imported
    elsif analysis&.failed? then :failed
    else :available
    end
  end

  # A transcription's transposition choices, e.g. ["-1 semitone", -1] or ["None", 0]
  def transposition_options
    TranscriptionJob::TRANSPOSITIONS.map do |semitones|
      [semitones.zero? ? "None" : "#{format('%+d', semitones)} #{'semitone'.pluralize(semitones.abs)}", semitones]
    end
  end

  # e.g. "Today", "Yesterday", "3 days ago", or "Jun 4" for dates over a week ago
  def relative_date(date, today: Date.current)
    case (today - date).to_i
      when 0 then "Today"
      when 1 then "Yesterday"
      when 2..6 then "#{(today - date).to_i} days ago"
      else date.strftime('%b %-d')
    end
  end
end
