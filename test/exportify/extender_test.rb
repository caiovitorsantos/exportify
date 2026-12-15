# frozen_string_literal: true

require 'test_helper'
require 'exportify/extender'
require 'tmpdir'
require 'open3'

class ExtenderTest < Minitest::Test
  SEGMENTS = [{ start: 0.0, end: 10.0 }, { start: 4.0, end: 10.0 }, { start: 10.0, end: 30.0 }].freeze

  def test_output_name
    assert_equal 'Queen - Bohemian Rhapsody (Extended).mp3',
                 Exportify::Extender.output_name('Queen - Bohemian Rhapsody.mp3')
  end

  def test_output_name_sanitizes_forbidden_characters
    assert_equal 'A - B C (Extended).mp3', Exportify::Extender.output_name('A - B: C.mp3')
  end

  def test_validate_ok
    assert_nil Exportify::Extender.validate(SEGMENTS, 2.0, 30.0)
  end

  def test_validate_rejects_start_not_before_end
    assert_kind_of String, Exportify::Extender.validate([{ start: 5.0, end: 5.0 }], 1.0, 30.0)
  end

  def test_validate_rejects_end_past_duration
    assert_kind_of String, Exportify::Extender.validate([{ start: 0.0, end: 31.0 }], 1.0, 30.0)
  end

  def test_validate_rejects_negative_start
    assert_kind_of String, Exportify::Extender.validate([{ start: -1.0, end: 5.0 }], 1.0, 30.0)
  end

  def test_validate_rejects_crossfade_not_smaller_than_shortest_segment
    assert_kind_of String, Exportify::Extender.validate(SEGMENTS, 6.0, 30.0)
  end

  def test_validate_rejects_non_positive_crossfade
    assert_kind_of String, Exportify::Extender.validate(SEGMENTS, 0.0, 30.0)
  end

  def test_validate_rejects_empty_list
    assert_kind_of String, Exportify::Extender.validate([], 1.0, 30.0)
  end

  def test_validate_rejects_too_many_segments
    many = Array.new(51) { { start: 0.0, end: 10.0 } }

    assert_kind_of String, Exportify::Extender.validate(many, 1.0, 30.0)
  end

  def test_validate_rejects_malformed_segment
    assert_kind_of String, Exportify::Extender.validate([{ start: 'x', end: 5.0 }], 1.0, 30.0)
  end

  def test_final_duration_subtracts_crossfades
    assert_in_delta 32.0, Exportify::Extender.final_duration(SEGMENTS, 2.0)
  end

  def test_filter_graph_chains_acrossfade
    graph = Exportify::Extender.filter_graph(SEGMENTS.first(2), 2.0)

    assert_includes graph, 'atrim=start=0.0:end=10.0'
    assert_includes graph, 'asetpts=PTS-STARTPTS'
    assert_includes graph, 'acrossfade=d=2.0:c1=qsin:c2=qsin'
    assert_includes graph, '[out]'
  end

  def test_filter_graph_single_segment_has_no_acrossfade
    graph = Exportify::Extender.filter_graph(SEGMENTS.first(1), 2.0)

    refute_includes graph, 'acrossfade'
    assert_includes graph, '[out]'
  end

  def tools?
    system('ffmpeg -version', out: File::NULL, err: File::NULL) &&
      system('python3', '-c', 'import mutagen', out: File::NULL, err: File::NULL)
  end

  def make_source(dir)
    src = File.join(dir, 'Art - Title.mp3')
    system('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=6', src)
    system('python3', '-c', <<~PY, src)
      import sys
      from mutagen.id3 import ID3, TIT2, TBPM
      t = ID3()
      t['TIT2'] = TIT2(encoding=3, text='Title')
      t['TBPM'] = TBPM(encoding=3, text='120')
      t.save(sys.argv[1])
    PY
    src
  end

  def test_render_real_file
    skip 'ffmpeg/mutagen ausentes' unless tools?

    Dir.mktmpdir do |dir|
      src = make_source(dir)
      segments = [{ start: 0.0, end: 4.0 }, { start: 2.0, end: 4.0 }, { start: 4.0, end: 6.0 }]
      dest = Exportify::Extender.render(src, segments, 1.0)

      assert_equal File.join(dir, 'Art - Title (Extended).mp3'), dest
      tags = Exportify::Library.read_tags(dest)

      assert_in_delta 6.0, tags[:duration_seconds], 0.4
      assert_equal ['Title (Extended)', '120'], tags.values_at(:title, :bpm)
      assert_equal 'Title', Exportify::Library.read_tags(src)[:title]
      assert_empty Dir.glob(File.join(dir, '*.tmp'))
    end
  end

  def test_render_refuses_existing_destination
    skip 'ffmpeg/mutagen ausentes' unless tools?

    Dir.mktmpdir do |dir|
      src = make_source(dir)
      segments = [{ start: 0.0, end: 4.0 }, { start: 2.0, end: 4.0 }]
      Exportify::Extender.render(src, segments, 1.0)

      assert_raises(Exportify::Extender::Error) { Exportify::Extender.render(src, segments, 1.0) }
    end
  end

  def test_temp_path_is_unique_per_call
    dest = '/x/A - B (Extended).mp3'

    refute_equal Exportify::Extender.temp_path(dest), Exportify::Extender.temp_path(dest)
    assert Exportify::Extender.temp_path(dest).start_with?(dest)
  end

  def test_concurrent_renders_publish_exactly_one_intact_file
    skip 'ffmpeg/mutagen ausentes' unless tools?

    Dir.mktmpdir do |dir|
      src = make_source(dir)
      segments = [{ start: 0.0, end: 4.0 }, { start: 2.0, end: 4.0 }, { start: 4.0, end: 6.0 }]
      results = Array.new(2) do
        Thread.new do
          Exportify::Extender.render(src, segments, 1.0)
        rescue Exportify::Extender::Error => e
          e
        end
      end.map(&:value)

      published = results.grep(String)

      assert_equal 1, published.size
      assert_in_delta 6.0, Exportify::Library.read_tags(published.first)[:duration_seconds], 0.4
      assert_empty Dir.glob(File.join(dir, '*.tmp'))
    end
  end

  def test_clamp_pulls_slightly_overlong_ends_back_to_duration
    clamped = Exportify::Extender.clamp([{ start: 0.0, end: 30.1 }], 30.0)

    assert_equal [{ start: 0.0, end: 30.0 }], clamped
  end

  def test_clamp_leaves_clearly_out_of_range_ends_for_validation
    assert_equal [{ start: 0.0, end: 31.0 }], Exportify::Extender.clamp([{ start: 0.0, end: 31.0 }], 30.0)
  end

  def test_render_invalid_segments_raises_without_leftovers
    skip 'ffmpeg/mutagen ausentes' unless tools?

    Dir.mktmpdir do |dir|
      src = make_source(dir)

      assert_raises(Exportify::Extender::Error) do
        Exportify::Extender.render(src, [{ start: 0.0, end: 99.0 }], 1.0)
      end
      assert_equal ['Art - Title.mp3'], Dir.children(dir)
    end
  end
end
