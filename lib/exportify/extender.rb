# frozen_string_literal: true

require 'open3'
require 'securerandom'
require_relative 'downloader'
require_relative 'library'

module Exportify
  # Monta uma versão estendida de uma faixa a partir de uma lista de segmentos
  # [{ start:, end: }] (segundos da original) emendados com crossfade.
  module Extender
    SUFFIX = ' (Extended)'
    MAX_SEGMENTS = 50
    # O navegador e o mutagen medem a duração de um MP3 de forma um pouco diferente.
    DURATION_TOLERANCE = 0.25

    class Error < StandardError; end

    module_function

    def output_name(filename)
      "#{Downloader.sanitize(File.basename(filename, '.mp3'))}#{SUFFIX}.mp3"
    end

    # Retorna a mensagem de erro (pt-BR) ou nil se o pedido é válido.
    def validate(segments, crossfade, duration)
      return 'Informe ao menos um segmento.' if !segments.is_a?(Array) || segments.empty?
      return "Máximo de #{MAX_SEGMENTS} segmentos." if segments.size > MAX_SEGMENTS
      return 'Crossfade inválido.' unless crossfade.is_a?(Numeric) && crossfade.positive?

      segments.each do |seg|
        error = segment_error(seg, duration)
        return error if error
      end
      shortest = segments.map { |s| s[:end] - s[:start] }.min
      shortest <= crossfade ? 'Crossfade deve ser menor que o menor segmento.' : nil
    end

    def segment_error(seg, duration)
      start = seg.is_a?(Hash) ? seg[:start] : nil
      stop  = seg.is_a?(Hash) ? seg[:end] : nil
      return 'Segmento malformado.' unless start.is_a?(Numeric) && stop.is_a?(Numeric)
      return 'Segmento fora da faixa.' if start.negative? || stop > duration
      return 'Início deve ser menor que o fim.' unless start < stop

      nil
    end

    # Fins que passam da duração por até DURATION_TOLERANCE voltam para a duração;
    # o que passa disso segue para validate recusar.
    def clamp(segments, duration)
      segments.map do |seg|
        next seg unless seg.is_a?(Hash) && seg[:end].is_a?(Numeric)

        seg[:end] > duration && seg[:end] <= duration + DURATION_TOLERANCE ? seg.merge(end: duration) : seg
      end
    end

    # Um nome por chamada: dois jobs do mesmo destino nunca escrevem no mesmo arquivo.
    def temp_path(dest)
      "#{dest}.#{Process.pid}.#{SecureRandom.hex(4)}.tmp"
    end

    def final_duration(segments, crossfade)
      segments.sum { |s| s[:end] - s[:start] } - (crossfade * (segments.size - 1))
    end

    def filter_graph(segments, crossfade)
      trims = segments.each_with_index.map do |seg, i|
        "[0:a]atrim=start=#{seg[:start].round(3)}:end=#{seg[:end].round(3)},asetpts=PTS-STARTPTS[s#{i}]"
      end
      return "#{trims.first};[s0]anull[out]" if segments.size == 1

      joins = (1...segments.size).map do |i|
        left  = i == 1 ? '[s0]' : "[x#{i - 1}]"
        label = i == segments.size - 1 ? '[out]' : "[x#{i}]"
        "#{left}[s#{i}]acrossfade=d=#{crossfade.round(3)}:c1=qsin:c2=qsin#{label}"
      end
      (trims + joins).join(';')
    end

    # Renderiza em arquivo temporário, copia as tags e só então publica o
    # destino (sem sobrescrever). Devolve o caminho do arquivo novo.
    def render(src, segments, crossfade)
      duration = Library.read_tags(src)&.dig(:duration_seconds) or raise Error, 'Não foi possível ler a faixa.'
      error = validate(segments, crossfade, duration)
      raise Error, error if error

      dest = File.join(File.dirname(src), output_name(File.basename(src)))
      raise Error, 'Já existe uma versão estendida desta faixa.' if File.exist?(dest)

      tmp = temp_path(dest)
      encode(src, tmp, filter_graph(segments, crossfade))
      copy_tags(src, tmp)
      publish(tmp, dest)
      dest
    ensure
      File.delete(tmp) if tmp && File.exist?(tmp)
    end

    def encode(src, tmp, graph)
      _out, err, status = Open3.capture3('ffmpeg', '-y', '-v', 'error', '-i', src,
                                         '-filter_complex', graph, '-map', '[out]',
                                         '-q:a', '0', '-f', 'mp3', tmp)
      raise Error, "ffmpeg falhou: #{err.lines.last.to_s.strip}" unless status.success?
    rescue Errno::ENOENT
      raise Error, 'ffmpeg não encontrado. Instale com: brew install ffmpeg'
    end

    # Copia todos os frames ID3 (inclusive capa, TBPM, TKEY); só o título ganha o sufixo.
    def copy_tags(src, tmp)
      script = <<~PY
        import sys
        from mutagen.id3 import ID3
        tags = ID3(sys.argv[1])
        if 'TIT2' in tags:
            tags['TIT2'].text = [str(tags['TIT2'].text[0]) + sys.argv[3]]
        tags.save(sys.argv[2])
      PY
      _out, err, status = Open3.capture3('python3', '-c', script, src, tmp, SUFFIX)
      raise Error, "Falha ao copiar tags: #{err.lines.last.to_s.strip}" unless status.success?
    end

    # link falha se o destino apareceu no meio do caminho (dois jobs iguais).
    def publish(tmp, dest)
      File.link(tmp, dest)
    rescue Errno::EEXIST
      raise Error, 'Já existe uma versão estendida desta faixa.'
    end
  end
end
