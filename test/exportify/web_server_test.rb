# frozen_string_literal: true

require 'test_helper'
require 'exportify/web_server'
require 'net/http'
require 'tmpdir'
require 'fileutils'
require 'json'

class WebServerTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def with_server
    Exportify::Config.stub(:output_dir, @dir) do
      server = Exportify::WebServer.build_server(0)
      thread = Thread.new { server.start }

      yield server.config[:Port]
    ensure
      server.shutdown
      thread&.join
    end
  end

  def test_get_root_lists_playlists
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))

      assert_equal '200', response.code
      assert_includes response.body, 'Rock'
    end
  end

  def test_get_root_renders_sidebar_and_topbar
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))

      assert_includes response.body, 'class="sidebar"'
      assert_includes response.body, 'id="search-input"'
    end
  end

  def test_get_root_renders_playlist_list_and_search_text
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))

      assert_includes response.body, 'class="playlist-list"'
      assert_includes response.body, 'data-search-text="Rock"'
    end
  end

  def test_get_root_shows_empty_state_when_no_playlists
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))

      assert_equal '200', response.code
      assert_includes response.body, 'exportify'
    end
  end

  def test_get_unknown_path_returns404
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/does-not-exist"))

      assert_equal '404', response.code
    end
  end

  def test_get_playlist_lists_tracks
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock"))

      assert_equal '200', response.code
      assert_includes response.body, 'Bohemian Rhapsody'
    end
  end

  def test_get_playlist_renders_sortable_track_table
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock"))

      assert_includes response.body, 'class="tracks"'
      assert_includes response.body, 'data-sort="bpm"'
    end
  end

  def test_get_unknown_playlist_returns404
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Unknown"))

      assert_equal '404', response.code
    end
  end

  def test_format_duration_formats_minutes_and_seconds
    assert_equal '5:54', Exportify::WebServer.format_duration(354.4)
  end

  def test_format_duration_returns_dash_for_nil
    assert_equal '—', Exportify::WebServer.format_duration(nil)
  end

  def test_format_file_size_formats_kilobytes
    assert_equal '2.0 KB', Exportify::WebServer.format_file_size(2048)
  end

  def test_format_file_size_formats_megabytes
    assert_equal '2.0 MB', Exportify::WebServer.format_file_size(2 * 1_048_576)
  end

  def test_format_file_size_returns_dash_for_nil
    assert_equal '—', Exportify::WebServer.format_file_size(nil)
  end

  def test_get_track_shows_details_and_player
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      url = URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/Queen%20-%20Bohemian%20Rhapsody.mp3")
      response = Net::HTTP.get_response(url)

      assert_equal '200', response.code
      assert_includes response.body, 'Bohemian Rhapsody'
      assert_includes response.body, '<audio'
    end
  end

  def test_get_track_renders_facts_without_cover
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      url = URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/Queen%20-%20Bohemian%20Rhapsody.mp3")
      response = Net::HTTP.get_response(url)

      assert_includes response.body, 'track-facts'
      refute_includes response.body, 'cover'
    end
  end

  def test_get_unknown_track_returns_404 # rubocop:disable Naming/VariableNumber
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/missing.mp3"))

      assert_equal '404', response.code
    end
  end

  def test_get_style_css_is_served
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/assets/style.css"))

      assert_equal '200', response.code
    end
  end

  def test_get_app_js_is_served
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/assets/app.js"))

      assert_equal '200', response.code
    end
  end

  def test_post_playlists_creates_job_for_valid_url
    with_server do |port|
      Exportify::Jobs.stub(:start, ->(_cmd) { 'job123' }) do
        uri = URI("http://127.0.0.1:#{port}/playlists")
        response = Net::HTTP.post_form(uri, 'url' => 'https://open.spotify.com/playlist/abc123')

        assert_equal '202', response.code
        assert_equal({ 'job_id' => 'job123' }, JSON.parse(response.body))
      end
    end
  end

  def test_post_playlists_rejects_invalid_url
    with_server do |port|
      uri = URI("http://127.0.0.1:#{port}/playlists")
      response = Net::HTTP.post_form(uri, 'url' => 'https://example.com/whatever')

      assert_equal '400', response.code
      assert JSON.parse(response.body)['error']
    end
  end

  def test_post_playlists_rejects_url_starting_with_dash
    with_server do |port|
      Exportify::Jobs.stub(:start, ->(_cmd) { flunk 'Jobs.start should not have been called' }) do
        uri = URI("http://127.0.0.1:#{port}/playlists")
        response = Net::HTTP.post_form(uri, 'url' => '-fopen.spotify.com/playlist/xyz')

        assert_equal '400', response.code
        assert JSON.parse(response.body)['error']
      end
    end
  end

  def test_post_playlists_threads_url_and_browser_into_command
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists")
        Net::HTTP.post_form(uri, 'url' => 'https://open.spotify.com/playlist/abc123', 'browser' => 'chrome')
      end
    end

    assert_includes received_cmd, 'https://open.spotify.com/playlist/abc123'
    assert_includes received_cmd, '--browser=chrome'
  end

  def test_post_playlists_omits_browser_flag_when_blank
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists")
        Net::HTTP.post_form(uri, 'url' => 'https://open.spotify.com/playlist/abc123')
      end
    end

    refute(received_cmd.any? { |arg| arg.start_with?('--browser') })
  end

  def test_get_job_status_returns_json
    with_server do |port|
      Exportify::Jobs.stub(:status, ->(id) { { status: 'done', log: ['ok'] } if id == 'job123' }) do
        response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/jobs/job123"))

        assert_equal '200', response.code
        assert_equal({ 'status' => 'done', 'log' => ['ok'] }, JSON.parse(response.body))
      end
    end
  end

  def test_get_unknown_job_returns_404 # rubocop:disable Naming/VariableNumber
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/jobs/does-not-exist"))

      assert_equal '404', response.code
    end
  end

  def test_post_retag_uses_stored_source_url_and_browser
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    File.write(
      File.join(@dir, 'Rock', '.exportify.json'),
      '{"url":"https://open.spotify.com/playlist/abc123","browser":"chrome"}'
    )
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists/Rock/retag")
        response = Net::HTTP.post_form(uri, {})

        assert_equal '202', response.code
      end
    end

    assert_includes received_cmd, 'https://open.spotify.com/playlist/abc123'
    assert_includes received_cmd, '--retag'
    assert_includes received_cmd, '--browser=chrome'
  end

  def test_post_sync_uses_stored_source_url
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    File.write(File.join(@dir, 'Rock', '.exportify.json'), '{"url":"https://open.spotify.com/playlist/abc123"}')
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists/Rock/sync")
        Net::HTTP.post_form(uri, {})
      end
    end

    assert_includes received_cmd, '--sync'
    refute_includes received_cmd, '--retag'
  end

  def test_post_sync_url_param_overrides_stored_source
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    File.write(File.join(@dir, 'Rock', '.exportify.json'), '{"url":"https://open.spotify.com/playlist/abc123"}')
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists/Rock/sync")
        Net::HTTP.post_form(uri, 'url' => 'https://open.spotify.com/playlist/xyz')
      end
    end

    assert_includes received_cmd, 'https://open.spotify.com/playlist/xyz'
    refute_includes received_cmd, 'https://open.spotify.com/playlist/abc123'
  end

  def test_post_retag_without_stored_source_accepts_url_param
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    received_cmd = nil

    with_server do |port|
      Exportify::Jobs.stub(:start, lambda { |cmd|
        received_cmd = cmd
        'job123'
      }) do
        uri = URI("http://127.0.0.1:#{port}/playlists/Rock/retag")
        response = Net::HTTP.post_form(uri, 'url' => 'https://open.spotify.com/playlist/xyz')

        assert_equal '202', response.code
      end
    end

    assert_includes received_cmd, 'https://open.spotify.com/playlist/xyz'
  end

  def test_post_retag_without_stored_source_rejects_url_starting_with_dash
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))

    with_server do |port|
      Exportify::Jobs.stub(:start, ->(_cmd) { flunk 'Jobs.start should not have been called' }) do
        uri = URI("http://127.0.0.1:#{port}/playlists/Rock/retag")
        response = Net::HTTP.post_form(uri, 'url' => '-x')

        assert_equal '400', response.code
        assert JSON.parse(response.body)['error']
      end
    end
  end

  def test_post_retag_without_stored_source_or_url_param_returns422
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))

    with_server do |port|
      uri = URI("http://127.0.0.1:#{port}/playlists/Rock/retag")
      response = Net::HTTP.post_form(uri, {})

      assert_equal '422', response.code
    end
  end

  def test_post_retag_unknown_playlist_returns_404 # rubocop:disable Naming/VariableNumber
    with_server do |port|
      uri = URI("http://127.0.0.1:#{port}/playlists/Unknown/retag")
      response = Net::HTTP.post_form(uri, {})

      assert_equal '404', response.code
    end
  end

  def test_get_playlist_exposes_source_url_for_view
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    File.write(File.join(@dir, 'Rock', '.exportify.json'), '{"url":"https://open.spotify.com/playlist/abc123"}')

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock"))

      assert_includes response.body, 'data-source-url="https://open.spotify.com/playlist/abc123"'
    end
  end

  def test_get_root_renders_create_playlist_trigger
    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))

      assert_includes response.body, 'data-job-trigger="create"'
      assert_includes response.body, 'id="job-modal"'
    end
  end

  def test_get_playlist_renders_retag_and_sync_triggers
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', 'Queen - Bohemian Rhapsody.mp3'))

    with_server do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock"))

      assert_includes response.body, 'data-job-trigger="retag"'
      assert_includes response.body, 'data-job-trigger="sync"'
      assert_includes response.body, 'data-playlist="Rock"'
    end
  end

  TRACK = 'Queen - X.mp3'
  TRACK_URL = '/playlists/Rock/faixas/Queen%20-%20X.mp3'

  def with_track(name = TRACK)
    FileUtils.mkdir_p(File.join(@dir, 'Rock'))
    FileUtils.touch(File.join(@dir, 'Rock', name))
    with_server { |port| yield port } # rubocop:disable Style/ExplicitBlockArgument
  end

  def post_json(port, path, payload)
    Net::HTTP.post(URI("http://127.0.0.1:#{port}#{path}"), payload.is_a?(String) ? payload : JSON.generate(payload),
                   'Content-Type' => 'application/json')
  end

  def edit_payload(crossfade: 2)
    { segments: [{ start: 0, end: 10 }, { start: 4, end: 10 }, { start: 10, end: 30 }], crossfade: crossfade }
  end

  def test_beats_endpoint_returns_beats
    with_track do |port|
      Exportify::Analyzer.stub(:beats, [0.5, 1.0]) do
        response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}#{TRACK_URL}/beats"))

        assert_equal '200', response.code
        assert_equal({ 'beats' => [0.5, 1.0] }, JSON.parse(response.body))
      end
    end
  end

  def test_beats_endpoint_returns_empty_list_when_no_beats
    with_track do |port|
      Exportify::Analyzer.stub(:beats, []) do
        response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}#{TRACK_URL}/beats"))

        assert_equal({ 'beats' => [] }, JSON.parse(response.body))
      end
    end
  end

  def test_beats_endpoint_unknown_track_is_not_found
    with_track do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/Nope.mp3/beats"))

      assert_equal '404', response.code
    end
  end

  def test_editar_page_renders_for_track_with_special_characters
    with_track("O Brother 'x' & y - Z.mp3") do |port|
      url = URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/O%20Brother%20%27x%27%20%26%20y%20-%20Z.mp3/editar")
      response = Net::HTTP.get_response(url)

      assert_equal '200', response.code
      assert_includes response.body, 'id="editor"'
      assert_includes response.body, '&#39;x&#39; &amp; y'
    end
  end

  def test_editar_unknown_track_is_not_found
    with_track do |port|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/Nope.mp3/editar"))

      assert_equal '404', response.code
    end
  end

  def test_editar_path_traversal_is_not_found
    with_track do |port|
      response = Net::HTTP.get_response(
        URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/..%2F..%2Fetc%2Fpasswd/editar")
      )

      assert_equal '404', response.code
    end
  end

  def test_post_editar_starts_job
    cmd = nil
    with_track do |port|
      Exportify::Library.stub(:read_tags, { duration_seconds: 30.0 }) do
        Exportify::Jobs.stub(:start, lambda { |c|
          cmd = c
          'job9'
        }) do
          response = post_json(port, "#{TRACK_URL}/editar", edit_payload)

          assert_equal '202', response.code
          assert_equal({ 'job_id' => 'job9' }, JSON.parse(response.body))
        end
      end
    end

    assert_equal ['edit', File.join(@dir, 'Rock', TRACK), '--crossfade=2.0'], [cmd[2], cmd[3], cmd[5]]
    assert_equal 3, JSON.parse(cmd[4].delete_prefix('--segments=')).size
  end

  def test_post_editar_invalid_segments_is_unprocessable_without_job
    with_track do |port|
      Exportify::Library.stub(:read_tags, { duration_seconds: 30.0 }) do
        Exportify::Jobs.stub(:start, ->(_c) { flunk 'job não deveria iniciar' }) do
          response = post_json(port, "#{TRACK_URL}/editar", edit_payload(crossfade: 20))

          assert_equal '422', response.code
          assert JSON.parse(response.body)['error']
        end
      end
    end
  end

  def test_post_editar_bad_json_is_unprocessable
    with_track do |port|
      assert_equal '422', post_json(port, "#{TRACK_URL}/editar", 'não é json').code
    end
  end

  def test_post_editar_existing_destination_is_conflict
    with_track do |port|
      FileUtils.touch(File.join(@dir, 'Rock', 'Queen - X (Extended).mp3'))
      Exportify::Library.stub(:read_tags, { duration_seconds: 30.0 }) do
        response = post_json(port, "#{TRACK_URL}/editar", edit_payload)

        assert_equal '409', response.code
      end
    end
  end

  def test_post_editar_unknown_track_is_not_found
    with_track do |port|
      assert_equal '404', post_json(port, '/playlists/Rock/faixas/Nope.mp3/editar', edit_payload).code
    end
  end

  def test_track_with_plus_and_percent_in_name_is_found
    ['C+C Music Factory - Sweat.mp3', '100% Pure Love.mp3'].each do |name|
      FileUtils.mkdir_p(File.join(@dir, 'Rock'))
      FileUtils.touch(File.join(@dir, 'Rock', name))
    end

    with_server do |port|
      %w[C%2BC%20Music%20Factory%20-%20Sweat.mp3 100%25%20Pure%20Love.mp3].each do |encoded|
        ['', '/editar', '/beats'].each do |suffix|
          response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/Rock/faixas/#{encoded}#{suffix}"))

          assert_equal '200', response.code, "#{encoded}#{suffix}"
        end
      end
    end
  end

  def test_playlist_with_plus_in_name_is_found
    FileUtils.mkdir_p(File.join(@dir, 'A+B'))
    FileUtils.touch(File.join(@dir, 'A+B', 'X - Y.mp3'))

    with_server do |port|
      assert_equal '200', Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/playlists/A%2BB")).code
    end
  end

  def test_post_editar_clamps_end_slightly_past_duration
    with_track do |port|
      Exportify::Library.stub(:read_tags, { duration_seconds: 30.0 }) do
        Exportify::Jobs.stub(:start, ->(_c) { 'job1' }) do
          payload = { segments: [{ start: 0, end: 30.1 }], crossfade: 1 }

          assert_equal '202', post_json(port, "#{TRACK_URL}/editar", payload).code
        end
      end
    end
  end

  def test_post_editar_rejects_non_json_content_type
    with_track do |port|
      Exportify::Library.stub(:read_tags, { duration_seconds: 30.0 }) do
        Exportify::Jobs.stub(:start, ->(_c) { flunk 'job não deveria iniciar' }) do
          response = Net::HTTP.post(URI("http://127.0.0.1:#{port}#{TRACK_URL}/editar"), JSON.generate(edit_payload),
                                    'Content-Type' => 'text/plain')

          assert_equal '415', response.code
        end
      end
    end
  end
end
