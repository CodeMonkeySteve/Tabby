# frozen_string_literal: true

require 'songsterr'

class SongsController < ApplicationController
  before_action :find_song, except: %i[index new create songsterr_search songsterr_import]
  before_action :find_playlist, only: :player

  def index
    @songs = Song.search(params[:q]).sorted(params[:sort], user: Current.user).preload(:analyses)
    @playlists = Current.user.playlists.order(:name)
  end

  # Songsterr songs matching the search, for importing
  def songsterr_search
    params[:q].present? or return redirect_to songs_path

    # cached, since the page refreshes as its imports progress
    results = Rails.cache.fetch(['songsterr_search', params[:q]], expires_in: 10.minutes) { Songsterr::Search.call(params[:q]) }
    @matches = results.map { Song::SongsterrMatch.from_result(it) }
    @imported = Song.for_songsterr_matches(@matches)
    @playlists = Current.user.playlists.order(:name)
  rescue Songsterr::Error => e
    @error = "Can't search Songsterr: #{e.message}"
  end

  # Starts importing a Songsterr song into its song (created without a score, if it's new), showing its card's progress
  def songsterr_import
    match = Song::SongsterrMatch.new(
      song_id: Integer(params.require(:song_id), 10),
      artist: params[:artist].to_s,
      title: params.require(:title),
      # keeps each track's place, for the page URL's track index
      track_types: Array(params[:track_types]).map { Song::INSTRUMENT_TYPES.map(&:to_s).include?(it) ? it : 'other' },
    )
    song = Song.for_songsterr_matches([match])[match.song_id] ||
           Song.new(source: :songsterr, title: match.title, artist: match.artist.presence)
    SongsterrImportJob.start(song, **match.to_h)
    render partial: 'songsterr_card', locals: { match:, song: }
  rescue ArgumentError, ActionController::ParameterMissing, ActiveRecord::RecordInvalid
    head :bad_request
  end

  def show; end

  def new
    @song = Song.new
  end

  def edit; end

  def create
    @song = Song.new(song_params)

    respond_to do |format|
      if @song.save
        process_media
        format.html { redirect_to @song, notice: "Song was successfully created." }
        format.json { render :player, status: :created, location: @song }
      else
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @song.errors, status: :unprocessable_content }
      end
    end
  end

  def update
    respond_to do |format|
      @song.assign_attributes(song_params)
      if @song.save
        process_media if @song.saved_change_to_score_data? || @song.saved_change_to_audio_data?
        format.html { redirect_to url_from(params[:return_to]) || @song, notice: "Song was successfully updated", status: :see_other }
        format.json { render :player, status: :ok, location: @song }
      else
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @song.errors, status: :unprocessable_content }
      end
    end
  end

  # Redisplays the edit form (unsaved, with its other changes) with cover art found for its title and artist
  def find_cover
    @song.assign_attributes(song_params)
    if (match = @song.fetch_cover_art)
      flash.now[:notice] = "Found the cover of #{match.album} on #{match.source.to_s.titleize}.  Save to keep it."
    else
      flash.now[:error] = "No cover art found for #{@song.artist} - #{@song.title}."
    end
    render :edit
  rescue CoverArt::Error => e
    flash.now[:error] = "Can't search for cover art: #{e.message}"
    render :edit
  end

  # Redisplays the edit form (unsaved, with its other changes) without its cover
  def remove_cover
    @song.assign_attributes(song_params.merge(remove_cover: true))
    flash.now[:notice] = "Save to delete the cover"
    render :edit
  end

  def destroy
    @song.destroy
    respond_to do |format|
      format.html { redirect_to songs_path, notice: "Song was successfully destroyed.", status: :see_other }
      format.json { head :no_content }
    end
  end

  def player
    @song.score or return redirect_to(@song)

    @playlists = Current.user.playlists.order(:name)
    @previous_song, @next_song = @playlist&.neighbors_of(@song)
    render layout: false
  end

  def score
    @song.score or return head :not_found
    send_data(@song.score.read, filename: @song.score.original_filename, content_type: @song.score.mime_type, disposition: 'inline')
  end

  def audio
    @song.audio or return head :not_found
    send_data(@song.audio.read, filename: @song.audio.original_filename, content_type: @song.audio.mime_type, disposition: 'inline')
  end

  def sync_points
    points = (params[:sync_points] || []).map do |sp|
      sp.permit(:barIndex, :barOccurence, :barPosition, :millisecondOffset).to_h
    end

    if @song.update(sync_points: points)
      head :ok
    else
      render json: @song.errors, status: :unprocessable_content
    end
  end

  # Replaces the song's sync points with ones found from its score and audio
  def auto_sync
    AutoSyncJob.start(@song) if @song.score && @song.audio
    redirect_to @song, status: :see_other
  end

  # Runs a tool again on the song, e.g. after it failed, or a transcription transposed
  def retry_analysis
    tool = params.expect(:tool).presence_in(Enum::SongAnalysisTool.values) or raise ActiveRecord::RecordNotFound
    @song.analyses.find_by!(tool:).retry!(**analysis_changes(tool))
    redirect_to @song, status: :see_other
  end

  def playlist
    if params[:new_playlist_name].present?
      Playlist.create!(name: params[:new_playlist_name], user: Current.user, songs: [@song])
    else
      Current.user.playlists.find(params.expect(:playlist)).include_song!(@song, included: params.expect(:checked).to_bool)
    end

    playlists = Current.user.playlists.order(:name)
    render partial: 'songs/playlist_menu', locals: { song: @song, playlists: }
  end

  def track_history
    date = params[:date].present? ? Date.parse(params[:date]) : Date.current
    duration = params[:duration].to_f

    PlayHistory.track!(user: Current.user, song: @song, date:, duration:)
    head :ok
  end

private

  # Finds the song by its current or an old slug, or its ID, redirecting pages to its current URL
  def find_song
    @song = Song.friendly.find(params.expect(:id))
    if request.get? && (params[:id] != @song.to_param)
      redirect_to url_for(id: @song, params: request.query_parameters), status: :moved_permanently
    end
  end

  # Finds the playlist being played (if any) by its current or an old slug, or its ID, redirecting to its current URL
  def find_playlist
    params[:playlist_id] or return

    @playlist = Current.user.playlists.friendly.find(params.expect(:playlist_id))
    if params[:playlist_id] != @playlist.to_param
      redirect_to url_for(playlist_id: @playlist, params: request.query_parameters), status: :moved_permanently
    end
  end

  # Transcribes the bass of a song's audio when it has no score, or syncs its score to its audio when it has no sync points
  def process_media
    if !@song.score
      TranscriptionJob.start(@song) if @song.audio
    elsif @song.audio && @song.sync_points.blank?
      AutoSyncJob.start(@song)
    end
  end

  def analysis_changes(tool)
    transpose = tool == 'transcription' && params[:transpose].presence or return {}
    { transpose: Integer(transpose, 10).clamp(TranscriptionJob::TRANSPOSITIONS) }
  rescue ArgumentError
    raise ActionController::BadRequest, "Invalid transposition"
  end

  def song_params
    sync_points = JSON.parse(params[:song][:sync_points].presence || '[]')
    params
      # files are uploads or cached file JSON from a form, or cached file hashes from JSON requests
      # remove_cover first, since attributes are assigned in this order, so a removed cover can be replaced
      .expect(song: [:title, :artist, :sync_points, :remove_cover, :cover, :cover_data, :score, :audio, { score: {}, audio: {}, track_types: [] }])
      .merge(sync_points:)
      .tap { it.delete(:track_types) if params[:song][:score].present? } # a new score's tracks are detected instead
  end
end
