# frozen_string_literal: true

require 'test_helper'
require 'exportify/web_server'
require 'json'

class CLITest < Minitest::Test
  def test_parallel_map_runs_concurrently_and_keeps_order
    mutex = Mutex.new
    running = peak = 0

    result = Exportify::CLI.parallel_map([1, 2, 3, 4], 2) do |n|
      mutex.synchronize do
        running += 1
        peak = [peak, running].max
      end
      sleep 0.05
      mutex.synchronize { running -= 1 }
      n * 10
    end

    assert_equal [10, 20, 30, 40], result
    assert_equal 2, peak
  end

  def test_parallel_map_with_no_items
    assert_empty Exportify::CLI.parallel_map([], 4) { |n| n }
  end

  def test_exits_without_playlist_url
    assert_output(nil, /Usage/) do
      assert_raises(SystemExit) { Exportify::CLI.run([]) }
    end
  end

  def test_exits_with_invalid_url
    assert_raises(SystemExit) { Exportify::CLI.run(['https://open.spotify.com/album/123']) }
  end

  def test_exits_without_credentials
    ENV.delete('SPOTIFY_CLIENT_ID')
    ENV.delete('SPOTIFY_CLIENT_SECRET')

    Exportify::Config.stub(:load, -> { {} }) do
      assert_output(nil, /exportify init/) do
        assert_raises(SystemExit) do
          Exportify::CLI.run(['https://open.spotify.com/playlist/abc123'])
        end
      end
    end
  ensure
    ENV['SPOTIFY_CLIENT_ID']     = 'fake_id'
    ENV['SPOTIFY_CLIENT_SECRET'] = 'fake_secret'
  end

  def test_init_saves_credentials_and_dir
    require 'tmpdir'
    saved = {}
    tty   = StringIO.new("#{Dir.tmpdir}/exportify_test\nmy_client_id\nmy_client_secret\n")

    Exportify::Config.stub(:load, -> { {} }) do
      Exportify::Config.stub(:save, ->(data) { saved = data }) do
        Exportify::CLI.stub(:open_tty, -> { tty }) do
          assert_output(/Configuração salva/) { Exportify::CLI.run_init }
        end
      end
    end

    assert_equal 'my_client_id',     saved['spotify_client_id']
    assert_equal 'my_client_secret', saved['spotify_client_secret']
    assert saved['output_dir']
  end

  def test_init_keeps_existing_secret_when_blank_input
    saved = {}
    cfg   = { 'spotify_client_id' => 'old_id', 'spotify_client_secret' => 'old_secret', 'output_dir' => 'musics' }
    tty   = StringIO.new("\n\n\n")

    Exportify::Config.stub(:load, -> { cfg }) do
      Exportify::Config.stub(:save, ->(data) { saved = data }) do
        Exportify::CLI.stub(:open_tty, -> { tty }) do
          assert_output(/Configuração salva/) { Exportify::CLI.run_init }
        end
      end
    end

    assert_equal 'old_id',     saved['spotify_client_id']
    assert_equal 'old_secret', saved['spotify_client_secret']
  end

  def test_extracts_playlist_id_from_url
    url   = 'https://open.spotify.com/playlist/4xFRymXBprhoyr25uvyp0U?si=abc'
    match = url.match(%r{playlist/([A-Za-z0-9]+)})

    assert_equal '4xFRymXBprhoyr25uvyp0U', match&.captures&.first
  end

  def test_extracts_playlist_id_without_query_string
    url   = 'https://open.spotify.com/playlist/4xFRymXBprhoyr25uvyp0U'
    match = url.match(%r{playlist/([A-Za-z0-9]+)})

    assert_equal '4xFRymXBprhoyr25uvyp0U', match&.captures&.first
  end

  def test_default_output_dir
    assert_equal 'musics', Exportify::CLI::DEFAULT_OUTPUT_DIR
  end

  def test_output_dir_uses_playlist_name_as_subdirectory
    base     = Exportify::CLI::DEFAULT_OUTPUT_DIR
    name     = 'Rock Clássico'
    sanitized = Exportify::Downloader.sanitize(name)
    expected  = File.expand_path(File.join(base, sanitized))

    assert_equal File.expand_path('musics/Rock Clássico'), expected
  end

  def test_retag_flag_parsed_by_optionparser
    require 'optparse'
    retag = false
    argv  = ['https://open.spotify.com/playlist/abc123', '--retag']

    OptionParser.new { |opts| opts.on('--retag') { retag = true } }.parse!(argv)

    assert retag
    assert_equal ['https://open.spotify.com/playlist/abc123'], argv
  end

  def test_sync_removes_files_not_in_playlist
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      expected_file = File.join(dir, 'Artist - Song.mp3')
      orphan_file   = File.join(dir, 'Old Artist - Removed Song.mp3')
      FileUtils.touch(expected_file)
      FileUtils.touch(orphan_file)

      tracks = [{ artist: 'Artist', name: 'Song' }]
      expected = tracks.to_set do |t|
        "#{Exportify::Downloader.sanitize(t[:artist])} - #{Exportify::Downloader.sanitize(t[:name])}.mp3"
      end

      Dir.glob(File.join(dir, '*.mp3')).each do |file|
        File.delete(file) unless expected.include?(File.basename(file))
      end

      assert_path_exists expected_file
      refute_path_exists orphan_file
    end
  end

  def test_sync_keeps_extended_files
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      playlist_dir = File.join(dir, 'P')
      FileUtils.mkdir_p(playlist_dir)
      Exportify::PlaylistMeta.write(playlist_dir, url: 'https://www.youtube.com/playlist?list=PL1',
                                                  source: :youtube, name: 'P')
      ['A - B.mp3', 'A - B (Extended).mp3', 'Velha - Faixa.mp3'].each do |name|
        FileUtils.touch(File.join(playlist_dir, name))
      end
      data = { name: 'P', tracks: [{ artist: 'A', name: 'B', raw_name: 'B', all_artists: 'A' }] }

      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, ->(*, **) { data }) do
          capture_io { Exportify::CLI.run(['P', '--sync', '--no-analyze']) }
        end
      end

      assert_path_exists File.join(playlist_dir, 'A - B.mp3')
      assert_path_exists File.join(playlist_dir, 'A - B (Extended).mp3')
      refute_path_exists File.join(playlist_dir, 'Velha - Faixa.mp3')
    end
  end

  def test_edit_prints_extended_name
    received = nil
    render = lambda do |src, segments, crossfade|
      received = [src, segments, crossfade]
      '/x/A - B (Extended).mp3'
    end

    Exportify::Extender.stub(:render, render) do
      out, = capture_io do
        Exportify::CLI.run(['edit', '/x/A - B.mp3', '--segments=[{"start":0,"end":10},{"start":4,"end":10.5}]',
                            '--crossfade=2'])
      end

      assert_includes out, "Extended: A - B (Extended).mp3\n"
    end
    assert_equal ['/x/A - B.mp3', [{ start: 0.0, end: 10.0 }, { start: 4.0, end: 10.5 }], 2.0], received
  end

  def test_edit_aborts_with_extender_error_message
    render = ->(*) { raise Exportify::Extender::Error, 'Já existe.' }

    Exportify::Extender.stub(:render, render) do
      _out, err = capture_io do
        error = assert_raises(SystemExit) do
          Exportify::CLI.run(['edit', '/x/A.mp3', '--segments=[{"start":0,"end":5}]', '--crossfade=1'])
        end

        refute_predicate error, :success?
      end

      assert_includes err, 'Já existe.'
    end
  end

  def test_edit_aborts_on_invalid_segments_json
    _out, err = capture_io do
      assert_raises(SystemExit) { Exportify::CLI.run(['edit', '/x/A.mp3', '--segments=nao-json', '--crossfade=1']) }
    end

    assert_includes err, 'segments'
  end

  def test_edit_requires_file_segments_and_crossfade
    capture_io do
      assert_raises(SystemExit) { Exportify::CLI.run(['edit']) }
    end
  end

  def test_sync_flag_parsed_by_optionparser
    require 'optparse'
    sync = false
    argv = ['https://open.spotify.com/playlist/abc123', '--sync']

    OptionParser.new { |opts| opts.on('--sync') { sync = true } }.parse!(argv)

    assert sync
    assert_equal ['https://open.spotify.com/playlist/abc123'], argv
  end

  def test_source_for_detects_spotify
    assert_equal :spotify, Exportify::CLI.source_for('https://open.spotify.com/playlist/abc123')
  end

  def test_source_for_detects_youtube
    assert_equal :youtube, Exportify::CLI.source_for('https://www.youtube.com/playlist?list=PL123')
  end

  def test_source_for_detects_youtube_music
    assert_equal :youtube, Exportify::CLI.source_for('https://music.youtube.com/playlist?list=PL123')
  end

  def test_source_for_returns_nil_for_unknown_domain
    assert_nil Exportify::CLI.source_for('https://example.com/whatever')
  end

  def test_source_for_detects_youtube_video
    assert_equal :youtube_video, Exportify::CLI.source_for('https://www.youtube.com/watch?v=abc123')
  end

  def test_source_for_detects_youtube_video_with_mix_list_param
    assert_equal :youtube_video, Exportify::CLI.source_for('https://www.youtube.com/watch?v=abc123&list=RDabc123')
  end

  def test_source_for_returns_nil_for_watch_url_without_v_param
    assert_nil Exportify::CLI.source_for('https://www.youtube.com/watch?list=PL123')
  end

  def test_resolve_target_returns_url_and_source_for_direct_url
    url = 'https://open.spotify.com/playlist/abc123'

    assert_equal [url, :spotify], Exportify::CLI.resolve_target(url)
  end

  def test_resolve_target_resolves_playlist_name_to_saved_url
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      playlist_dir = File.join(dir, 'Deep House')
      FileUtils.mkdir_p(playlist_dir)
      Exportify::PlaylistMeta.write(
        playlist_dir,
        url: 'https://open.spotify.com/playlist/abc123',
        source: :spotify,
        name: 'Deep House'
      )

      Exportify::Config.stub(:output_dir, dir) do
        assert_equal(
          ['https://open.spotify.com/playlist/abc123', :spotify],
          Exportify::CLI.resolve_target('Deep House')
        )
      end
    end
  end

  def test_resolve_target_returns_nil_for_playlist_without_saved_url
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'Deep House'))

      Exportify::Config.stub(:output_dir, dir) do
        assert_nil Exportify::CLI.resolve_target('Deep House')
      end
    end
  end

  def test_resolve_target_returns_nil_for_unknown_argument
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        assert_nil Exportify::CLI.resolve_target('Nao Existe')
      end
    end
  end

  def test_run_by_playlist_name_fetches_saved_url
    require 'tmpdir'
    received_url = nil

    Dir.mktmpdir do |dir|
      playlist_dir = File.join(dir, 'P')
      FileUtils.mkdir_p(playlist_dir)
      Exportify::PlaylistMeta.write(
        playlist_dir,
        url: 'https://www.youtube.com/playlist?list=PL123',
        source: :youtube,
        name: 'P'
      )

      fetch_stub = lambda do |url, **|
        received_url = url
        { name: 'P', tracks: [] }
      end

      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, fetch_stub) do
          Exportify::CLI.run(['P', '--sync'])
        end
      end
    end

    assert_equal 'https://www.youtube.com/playlist?list=PL123', received_url
  end

  def test_run_exits_for_playlist_name_without_saved_url
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'Deep House'))

      Exportify::Config.stub(:output_dir, dir) do
        assert_output(nil, /Deep House/) do
          assert_raises(SystemExit) { Exportify::CLI.run(['Deep House', '--sync']) }
        end
      end
    end
  end

  def test_run_saves_playlist_meta_without_query_string
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::CLI.stub(:fetch_spotify_playlist, ['Deep House', []]) do
          Exportify::CLI.run(['https://open.spotify.com/playlist/abc123?si=xyz'])
        end

        meta = Exportify::PlaylistMeta.read('Deep House')

        assert_equal 'https://open.spotify.com/playlist/abc123', meta[:url]
        assert_equal 'spotify', meta[:source]
        assert_equal 'Deep House', meta[:name]
      end
    end
  end

  def test_run_keeps_youtube_query_string_in_saved_meta
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, { name: 'P', tracks: [] }) do
          Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123'])
        end

        assert_equal 'https://www.youtube.com/playlist?list=PL123', Exportify::PlaylistMeta.read('P')[:url]
      end
    end
  end

  def test_sync_keeps_meta_file
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      playlist_dir = File.join(dir, 'P')
      FileUtils.mkdir_p(playlist_dir)
      FileUtils.touch(File.join(playlist_dir, 'Orphan - Track.mp3'))

      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, { name: 'P', tracks: [] }) do
          Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123', '--sync'])
        end
      end

      assert_path_exists File.join(playlist_dir, '.exportify.json')
      refute_path_exists File.join(playlist_dir, 'Orphan - Track.mp3')
    end
  end

  def test_youtube_source_skips_spotify_credentials_check
    require 'tmpdir'
    ENV.delete('SPOTIFY_CLIENT_ID')
    ENV.delete('SPOTIFY_CLIENT_SECRET')

    fake_data = {
      name: 'Minha Playlist',
      tracks: [
        { artist: 'Rick Astley', all_artists: 'Rick Astley', name: 'Never Gonna Give You Up',
          raw_name: 'Never Gonna Give You Up', album: 'Minha Playlist', year: '', track_number: 1,
          genre: '', video_id: 'vid1' }
      ]
    }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:load, -> { {} }) do
        Exportify::Config.stub(:output_dir, dir) do
          Exportify::YouTube.stub(:fetch_playlist, fake_data) do
            Exportify::Downloader.stub(:download, true) do
              Exportify::Tagger.stub(:tag, true) do
                assert_output(/1 tracks found/) do
                  Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123'])
                end
              end
            end
          end
        end
      end
    end
  ensure
    ENV['SPOTIFY_CLIENT_ID']     = 'fake_id'
    ENV['SPOTIFY_CLIENT_SECRET'] = 'fake_secret'
  end

  def test_youtube_url_query_string_is_not_stripped_before_fetch
    require 'tmpdir'
    received_url = nil
    fake_data = { name: 'P', tracks: [] }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        fetch_stub = lambda do |url, **|
          received_url = url
          fake_data
        end

        Exportify::YouTube.stub(:fetch_playlist, fetch_stub) do
          Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123'])
        end
      end
    end

    assert_equal 'https://www.youtube.com/playlist?list=PL123', received_url
  end

  def test_web_subcommand_starts_server_with_default_port
    called_with = nil

    Exportify::WebServer.stub(:start, ->(port:) { called_with = port }) do
      Exportify::CLI.run(['web'])
    end

    assert_equal 4567, called_with
  end

  def test_web_subcommand_accepts_custom_port
    called_with = nil

    Exportify::WebServer.stub(:start, ->(port:) { called_with = port }) do
      Exportify::CLI.run(['web', '--port', '8080'])
    end

    assert_equal 8080, called_with
  end

  def test_download_chaptered_video_skips_when_all_files_exist
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [
        { artist: 'Channel', name: 'Song A', video_id: 'vid1' },
        { artist: 'Channel', name: 'Song B', video_id: 'vid1' }
      ]
      FileUtils.touch(File.join(dir, 'Channel - Song A.mp3'))
      FileUtils.touch(File.join(dir, 'Channel - Song B.mp3'))

      result = nil
      Exportify::CLI.stub(:system, ->(*_args) { raise 'yt-dlp não deveria ser chamado' }) do
        result = Exportify::CLI.download_chaptered_video({ name: 'Video Title', tracks: tracks }, dir)
      end

      assert_equal({ ok: 0, skip: 2, failed: 0 }, result)
    end
  end

  def test_download_chaptered_video_downloads_renames_tags_and_cleans_up
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [
        { artist: 'Lady Gaga', name: 'Aftersoft', video_id: 'vid1' },
        { artist: 'Lady Gaga', name: 'Cloud Nine Room', video_id: 'vid1' }
      ]
      result = nil

      Exportify::CLI.stub(
        :system,
        lambda { |*_args|
          FileUtils.touch(File.join(dir, '1 - Aftersoft.mp3'))
          FileUtils.touch(File.join(dir, '2 - Cloud Nine Room.mp3'))
          FileUtils.touch(File.join(dir, 'Full Video Title.mp3'))
          true
        }
      ) do
        Exportify::Tagger.stub(:tag, true) do
          result = Exportify::CLI.download_chaptered_video({ name: 'Full Video Title', tracks: tracks }, dir)
        end
      end

      assert_equal({ ok: 2, skip: 0, failed: 0 }, result)
      assert_path_exists File.join(dir, 'Lady Gaga - Aftersoft.mp3')
      assert_path_exists File.join(dir, 'Lady Gaga - Cloud Nine Room.mp3')
      refute_path_exists File.join(dir, 'Full Video Title.mp3')
    end
  end

  def test_download_chaptered_video_keeps_extended_files
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [{ artist: 'Lady Gaga', name: 'Aftersoft', video_id: 'vid1' }]
      FileUtils.touch(File.join(dir, 'Lady Gaga - Aftersoft (Extended).mp3'))

      Exportify::CLI.stub(:system, lambda { |*_args|
        FileUtils.touch(File.join(dir, '1 - Aftersoft.mp3'))
        true
      }) do
        Exportify::Tagger.stub(:tag, true) do
          Exportify::CLI.download_chaptered_video({ name: 'Full Video Title', tracks: tracks }, dir)
        end
      end

      assert_path_exists File.join(dir, 'Lady Gaga - Aftersoft (Extended).mp3')
    end
  end

  def test_download_chaptered_video_retag_mode_tags_existing_files_only
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [
        { artist: 'Lady Gaga', name: 'Aftersoft', video_id: 'vid1' },
        { artist: 'Lady Gaga', name: 'Missing Track', video_id: 'vid1' }
      ]
      FileUtils.touch(File.join(dir, 'Lady Gaga - Aftersoft.mp3'))

      result = nil
      tagged = []

      Exportify::Tagger.stub(:tag, ->(path, _track) { tagged << path }) do
        Exportify::CLI.stub(:system, ->(*_args) { raise 'yt-dlp não deveria ser chamado em modo retag' }) do
          result = Exportify::CLI.download_chaptered_video(
            { name: 'Full Video Title', tracks: tracks }, dir, retag: true
          )
        end
      end

      assert_equal({ ok: 1, skip: 1, failed: 0 }, result)
      assert_equal [File.join(dir, 'Lady Gaga - Aftersoft.mp3')], tagged
    end
  end

  def test_youtube_video_source_with_chapters_calls_download_chaptered_video
    require 'tmpdir'

    fake_data = {
      name: 'Some Video',
      tracks: [
        { artist: 'Channel', name: 'Song A', video_id: 'vid1', chapter_start: 0.0, chapter_end: 10.0 }
      ],
      chaptered: true
    }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_video, fake_data) do
          fake_download = ->(_data, _output_dir, **) { { ok: 1, skip: 0, failed: 0 } }

          Exportify::CLI.stub(:download_chaptered_video, fake_download) do
            assert_output(/1 tracks found/) do
              Exportify::CLI.run(['https://www.youtube.com/watch?v=vid1'])
            end
          end
        end
      end
    end
  end

  def test_youtube_video_source_without_chapters_uses_standard_loop
    require 'tmpdir'

    fake_data = {
      name: 'Some Video',
      tracks: [
        { artist: 'Channel', name: 'Song A', video_id: 'vid1', all_artists: 'Channel', raw_name: 'Song A',
          album: 'Some Video', year: '', track_number: 1, genre: '' }
      ],
      chaptered: false
    }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_video, fake_data) do
          Exportify::Downloader.stub(:download, true) do
            Exportify::Tagger.stub(:tag, true) do
              assert_output(/1 tracks found/) do
                Exportify::CLI.run(['https://www.youtube.com/watch?v=vid1'])
              end
            end
          end
        end
      end
    end
  end

  def test_youtube_video_source_without_chapters_threads_browser_to_downloader
    require 'tmpdir'

    fake_data = {
      name: 'Some Video',
      tracks: [
        { artist: 'Channel', name: 'Song A', video_id: 'vid1', all_artists: 'Channel', raw_name: 'Song A',
          album: 'Some Video', year: '', track_number: 1, genre: '' }
      ],
      chaptered: false
    }
    received_browser = :not_called

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_video, fake_data) do
          download_stub = lambda { |_track, _output_dir, browser: nil|
            received_browser = browser
            true
          }

          Exportify::Downloader.stub(:download, download_stub) do
            Exportify::Tagger.stub(:tag, true) do
              Exportify::CLI.run(['https://www.youtube.com/watch?v=vid1', '--browser=safari'])
            end
          end
        end
      end
    end

    assert_equal 'safari', received_browser
  end

  def test_download_chaptered_video_handles_brackets_in_output_dir_name
    require 'tmpdir'

    Dir.mktmpdir do |base|
      dir = File.join(base, 'Lofi Hip Hop Mix [2024] {Full Album}')
      FileUtils.mkdir_p(dir)

      tracks = [
        { artist: 'Lofi Girl', name: 'Track One', video_id: 'vid1' },
        { artist: 'Lofi Girl', name: 'Track Two', video_id: 'vid1' }
      ]
      result = nil

      Exportify::CLI.stub(
        :system,
        lambda { |*_args|
          FileUtils.touch(File.join(dir, '1 - Track One.mp3'))
          FileUtils.touch(File.join(dir, '2 - Track Two.mp3'))
          FileUtils.touch(File.join(dir, 'Full Video.mp3'))
          true
        }
      ) do
        Exportify::Tagger.stub(:tag, true) do
          result = Exportify::CLI.download_chaptered_video({ name: 'Full Video', tracks: tracks }, dir)
        end
      end

      assert_equal({ ok: 2, skip: 0, failed: 0 }, result)
      assert_path_exists File.join(dir, 'Lofi Girl - Track One.mp3')
      assert_path_exists File.join(dir, 'Lofi Girl - Track Two.mp3')
      refute_path_exists File.join(dir, 'Full Video.mp3')
    end
  end

  def test_download_chaptered_video_threads_browser_to_yt_dlp
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [{ artist: 'Channel', name: 'Song A', video_id: 'vid1' }]
      received_args = nil

      Exportify::CLI.stub(
        :system,
        lambda { |*args|
          received_args = args
          FileUtils.touch(File.join(dir, '1 - Song A.mp3'))
          true
        }
      ) do
        Exportify::Tagger.stub(:tag, true) do
          Exportify::CLI.download_chaptered_video({ name: 'V', tracks: tracks }, dir, browser: 'chrome')
        end
      end

      assert_includes received_args, '--cookies-from-browser'
      assert_includes received_args, 'chrome'
    end
  end

  def test_download_runs_analysis_by_default
    require 'tmpdir'
    analyzed = []

    fake_data = {
      name: 'P',
      tracks: [
        { artist: 'A', name: 'Song', video_id: 'vid1', all_artists: 'A',
          raw_name: 'Song', album: 'P', year: '', track_number: 1, genre: '' }
      ]
    }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, fake_data) do
          # cria o arquivo para File.exist? passar
          Exportify::Downloader.stub(:download, lambda do |_t, out, **|
            FileUtils.touch(File.join(out, 'A - Song.mp3'))
            true
          end) do
            Exportify::Tagger.stub(:tag, true) do
              Exportify::Analyzer.stub(:analyze, { bpm: 128, key: 'Am' }) do
                Exportify::Tagger.stub(:tag_analysis, ->(path, **kw) { analyzed << [path, kw] }) do
                  Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123'])
                end
              end
            end
          end
        end
      end
    end

    assert_equal 1, analyzed.size
    assert_equal({ bpm: 128, key: 'Am' }, analyzed.first[1])
  end

  def test_no_analyze_flag_skips_analysis
    require 'tmpdir'

    fake_data = {
      name: 'P',
      tracks: [
        { artist: 'A', name: 'Song', video_id: 'vid1', all_artists: 'A',
          raw_name: 'Song', album: 'P', year: '', track_number: 1, genre: '' }
      ]
    }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, fake_data) do
          Exportify::Downloader.stub(:download, lambda do |_t, out, **|
            FileUtils.touch(File.join(out, 'A - Song.mp3'))
            true
          end) do
            Exportify::Tagger.stub(:tag, true) do
              # se a análise rodar, o raise falha o teste
              Exportify::Analyzer.stub(:analyze, ->(*_a) { raise 'não deveria analisar' }) do
                Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123', '--no-analyze'])
              end
            end
          end
        end
      end
    end
  end

  def test_download_chaptered_video_rejects_browser_starting_with_dash
    require 'tmpdir'

    Dir.mktmpdir do |dir|
      tracks = [{ artist: 'Channel', name: 'Song A', video_id: 'vid1' }]

      assert_raises(SystemExit) do
        Exportify::CLI.download_chaptered_video({ name: 'V', tracks: tracks }, dir, browser: '--exec=evil')
      end
    end
  end

  def test_analyze_playlist_skips_already_analyzed
    require 'tmpdir'

    Dir.mktmpdir do |root|
      dir = File.join(root, 'MinhaPlaylist')
      FileUtils.mkdir_p(dir)
      FileUtils.touch(File.join(dir, 'A - Song.mp3'))

      Exportify::Config.stub(:output_dir, root) do
        Exportify::Library.stub(:read_tags, { bpm: '128', key: 'Am' }) do
          Exportify::Analyzer.stub(:analyze, ->(*_a) { raise 'não deveria analisar' }) do
            assert_output(/1 skipped/) do
              Exportify::CLI.analyze_playlist('MinhaPlaylist')
            end
          end
        end
      end
    end
  end

  def test_analyze_playlist_analyzes_missing_and_tags
    require 'tmpdir'
    tagged = []

    Dir.mktmpdir do |root|
      dir = File.join(root, 'MinhaPlaylist')
      FileUtils.mkdir_p(dir)
      FileUtils.touch(File.join(dir, 'A - Song.mp3'))

      Exportify::Config.stub(:output_dir, root) do
        Exportify::Library.stub(:read_tags, { bpm: '', key: '' }) do
          Exportify::Analyzer.stub(:analyze, { bpm: 128, key: 'Am' }) do
            Exportify::Tagger.stub(:tag_analysis, ->(path, **kw) { tagged << [path, kw] }) do
              assert_output(/1 analyzed/) do
                Exportify::CLI.analyze_playlist('MinhaPlaylist')
              end
            end
          end
        end
      end
    end

    assert_equal 1, tagged.size
    assert_equal({ bpm: 128, key: 'Am' }, tagged.first[1])
  end

  def test_analyze_playlist_reanalyze_ignores_existing_tags
    require 'tmpdir'
    tagged = []

    Dir.mktmpdir do |root|
      dir = File.join(root, 'MinhaPlaylist')
      FileUtils.mkdir_p(dir)
      FileUtils.touch(File.join(dir, 'A - Song.mp3'))

      Exportify::Config.stub(:output_dir, root) do
        # já tem tags, mas --reanalyze força; read_tags nem deveria decidir skip
        Exportify::Analyzer.stub(:analyze, { bpm: 130, key: 'Em' }) do
          Exportify::Tagger.stub(:tag_analysis, ->(path, **kw) { tagged << [path, kw] }) do
            assert_output(/1 analyzed/) do
              Exportify::CLI.analyze_playlist('MinhaPlaylist', reanalyze: true)
            end
          end
        end
      end
    end

    assert_equal 1, tagged.size
  end

  def test_run_writes_browser_into_playlist_metadata
    require 'tmpdir'

    fake_data = { name: 'Minha Playlist', tracks: [] }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, fake_data) do
          Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123', '--browser=firefox'])
        end

        meta = Exportify::PlaylistMeta.read('Minha Playlist')

        assert_equal 'firefox', meta[:browser]
      end
    end
  end

  def test_run_without_browser_leaves_playlist_metadata_browser_nil
    require 'tmpdir'

    fake_data = { name: 'Minha Playlist', tracks: [] }

    Dir.mktmpdir do |dir|
      Exportify::Config.stub(:output_dir, dir) do
        Exportify::YouTube.stub(:fetch_playlist, fake_data) do
          Exportify::CLI.run(['https://www.youtube.com/playlist?list=PL123'])
        end

        meta = Exportify::PlaylistMeta.read('Minha Playlist')

        assert_nil meta[:browser]
      end
    end
  end
end
