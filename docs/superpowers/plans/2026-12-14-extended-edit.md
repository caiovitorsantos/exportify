# Editor de versão estendida — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Na web UI, editar uma faixa baixada (waveform + batidas, preview no navegador) e salvar `Artista - Título (Extended).mp3` ao lado da original.

**Architecture:** Um módulo novo `Extender` monta e roda o `ffmpeg` a partir de uma lista de segmentos + crossfade; um subcomando `exportify edit` o expõe ao CLI (e ao `Jobs`); três rotas novas no `WebServer`; o editor é uma view ERB + `public/editor.js` (Web Audio para preview e canvas para waveform).

**Tech Stack:** Ruby 3.3, WEBrick, ERB, JS puro, ffmpeg, aubio, mutagen (via python3), minitest.

**Spec:** `docs/superpowers/specs/2026-12-14-extended-edit-design.md`

## Global Constraints

- Nunca sobrescrever ou alterar o MP3 original; nome do destino `Artista - Título (Extended).mp3` via `Downloader.sanitize`.
- Sem dependência de JS nova e sem etapa de build; front em ERB + JS puro (Turbo já está no layout: inicializar em `turbo:load`).
- Crossfade em batidas inteiras (UI oferece 1, 2, 4 ou 8); curvas `qsin` no ffmpeg (`c1=qsin:c2=qsin`) para casar com o preview equal-power.
- Duração do resultado = soma dos segmentos − crossfade × (nº de segmentos − 1); a UI usa a mesma fórmula.
- Nome do arquivo precisa estar em `Dir.children` da pasta da playlist (padrão de `Library.track`).
- ffmpeg grava em arquivo temporário e só renomeia ao terminar, sem sobrescrever; falha remove o temporário. Encode `-q:a 0`.
- Tags: copiar todos os frames ID3 da original (capa, TBPM, TKEY inclusos); só TIT2 ganha o sufixo ` (Extended)`.
- `--sync` ignora arquivos terminando em ` (Extended).mp3`. (`--retag` já só toca nomes esperados da playlist, então não precisa mudar.)
- Faixa > ~15 min: aviso de carregamento lento. Sem batidas: editor abre com snap desligado.
- Commits só quando o usuário pedir; cada task termina com "pronto para commit".

## Review Focus

- Faixa sem batidas detectadas: `GET .../beats` devolve `{"beats":[]}` e o editor abre (teste na Task 4).
- Nome de faixa com espaço, aspas simples ou `&`: rotas e links precisam codificar/decodificar certo (teste na Task 4).
- `../` ou nome inexistente no lugar da faixa: 404, nunca lê fora da playlist (Task 4).
- Segmentos inválidos (início ≥ fim, fora da duração, crossfade ≥ menor segmento, > 50 segmentos): 422 sem iniciar job (Tasks 2 e 4).
- Destino já existe: 409; ffmpeg falhando não deixa arquivo parcial (Tasks 2 e 4).
- Um sync logo depois de criar uma extended não a apaga (Task 1).

---

## File Structure

- `lib/exportify/analyzer.rb` — modificar: extrair `beats`.
- `lib/exportify/extender.rb` — criar: validação, nome, grafo ffmpeg, render, cópia de tags.
- `lib/exportify/cli.rb` — modificar: subcomando `edit`; `--sync` ignora extended.
- `lib/exportify/web_server.rb` — modificar: 3 rotas.
- `views/editar.html.erb`, `public/editor.js`, `public/style.css`, `views/track.html.erb` — editor e botão.
- Testes: `analyzer_test.rb`, `extender_test.rb` (novo), `cli_test.rb`, `web_server_test.rb`.

---

### Task 1: `--sync` preserva as extended

**Files:** Modify `lib/exportify/cli.rb` (bloco `if sync`, ~linhas 98-108); Test `test/exportify/cli_test.rb`

**Interfaces:** Produces: constante `Exportify::Extender::SUFFIX = ' (Extended)'` — nesta task basta o literal no `cli.rb`; a Task 2 cria a constante e o `cli.rb` passa a usá-la.

- [ ] **Step 1: Teste.** Em `cli_test.rb`, seguindo o teste existente de `--sync` (copie o setup dele), `test_sync_keeps_extended_files`: pasta com `A - B.mp3` (esperada), `A - B (Extended).mp3` e `Velha - Faixa.mp3`. Após o sync: a extended e a esperada existem, `Velha - Faixa.mp3` foi removida.
- [ ] **Step 2:** Rodar `bundle exec rake test TEST=test/exportify/cli_test.rb` — falha (a extended é removida).
- [ ] **Step 3:** No loop do sync, pular arquivos cujo `File.basename(file, '.mp3')` termine com `' (Extended)'`.
- [ ] **Step 4:** Mesmo comando — passa. Pronto para commit.

### Task 2: `Analyzer.beats` e módulo `Extender`

**Files:** Modify `lib/exportify/analyzer.rb`; Create `lib/exportify/extender.rb`, `test/exportify/extender_test.rb`; Modify `lib/exportify.rb` (require) e `test/exportify/analyzer_test.rb`

**Interfaces:**
- Produces `Analyzer.beats(filepath) -> Array<Float>` (`[]` se aubio ausente/falhar); `detect_bpm` passa a usá-lo.
- Produces em `Extender`: `SUFFIX`, `MAX_SEGMENTS = 50`,
  `output_name(filename) -> String`,
  `validate(segments, crossfade, duration) -> String|nil` (mensagem de erro em pt-BR ou nil; segmentos são hashes `{start:, end:}` com Float),
  `final_duration(segments, crossfade) -> Float`,
  `filter_graph(segments, crossfade) -> String`,
  `render(src_path, segments, crossfade) -> String` (caminho do destino; levanta `Extender::Error` se o destino existe, ffmpeg falha ou validação falha).

- [ ] **Step 1: Testes do Analyzer.** Seguindo os stubs de `Open3.capture3` já usados em `analyzer_test.rb`: `test_beats_parses_timestamps` (saída `"0.50\n1.00\n1.52\n"` → `[0.5, 1.0, 1.52]`), `test_beats_empty_when_aubio_missing` (stub levanta `Errno::ENOENT` → `[]`), e os testes atuais de `detect_bpm` continuam verdes.
- [ ] **Step 2: Testes do Extender** (`extender_test.rb`):
  - `test_output_name`: `'Queen - Bohemian Rhapsody.mp3'` → `'Queen - Bohemian Rhapsody (Extended).mp3'`.
  - `test_validate_ok`: segmentos `[{0,10},{4,10},{10,30}]`, crossfade 2, duração 30 → `nil`.
  - `test_validate_rejects`: início ≥ fim; fim > duração; início < 0; crossfade ≥ menor segmento; crossfade ≤ 0; lista vazia; 51 segmentos — cada um retorna String.
  - `test_final_duration`: os segmentos acima com crossfade 2 → soma 10+6+20 = 36, menos 2×2 → `32.0`.
  - `test_filter_graph`: para 2 segmentos, a string contém `atrim=start=0.0:end=10.0`, `asetpts=PTS-STARTPTS` e `acrossfade=d=2.0:c1=qsin:c2=qsin`; para 1 segmento não contém `acrossfade`.
  - `test_render_real` (`skip` se `ffmpeg` ausente): gerar senoide de 6 s com `ffmpeg -f lavfi -i sine=d=6 x.mp3` num `Dir.mktmpdir`, copiar a tag TIT2 por mutagen se disponível (senão `skip`); render de `[{0,4},{2,4},{4,6}]`, crossfade 1 → arquivo `... (Extended).mp3` existe, duração (via `ffprobe`) ≈ 6.0 ± 0.3; original intocado; segundo render → `Extender::Error` (destino existe); nenhum `*.tmp` sobra.
- [ ] **Step 3:** Rodar `bundle exec rake test` nos dois arquivos — falham.
- [ ] **Step 4: Implementar.** `Analyzer.beats` é o trecho de `detect_bpm` que roda `aubio tempo` e extrai os timestamps. `Extender.filter_graph`: um `[0:a]atrim=start=S:end=E,asetpts=PTS-STARTPTS[sN]` por segmento e `acrossfade` em cadeia entre `[sN]`; saída rotulada `[out]`. `render`: valida (precisa da duração — leia via `Library.read_tags(src)[:duration_seconds]`), checa destino, roda `ffmpeg -y -i src -filter_complex ... -map [out] -q:a 0 -f mp3 tmp` com `Open3`, depois mutagen copia ID3 da original e acrescenta o sufixo ao TIT2 (padrão de `Tagger`), e `File.link(tmp, dest)` (levanta no EEXIST) + `File.delete(tmp)`; `ensure` remove o tmp.
- [ ] **Step 5:** Testes passam; rubocop sem ofensas novas (`bundle exec rubocop lib test`). Pronto para commit.

Atualizar na Task 1 o `cli.rb` para usar `Extender::SUFFIX` (um `require_relative 'extender'`).

### Task 3: subcomando `exportify edit`

**Files:** Modify `lib/exportify/cli.rb`; Test `test/exportify/cli_test.rb`

**Interfaces:** Consumes `Extender.render`. Produces: `exportify edit <arquivo.mp3> --segments=<json> --crossfade=<segundos>`; em sucesso imprime a linha `Extended: <nome do arquivo>` e sai com 0; em `Extender::Error` imprime a mensagem e sai com 1.

- [ ] **Step 1: Testes** (stub de `Extender.render`): `test_edit_prints_extended_name` (stub retorna `/x/A - B (Extended).mp3`; saída contém `Extended: A - B (Extended).mp3`), `test_edit_aborts_on_error` (stub levanta `Extender::Error, 'x'` → `SystemExit` com status 1), `test_edit_parses_segments` (o stub recebe `[{start: 0.0, end: 10.0}, ...]` e `2.0`).
- [ ] **Step 2:** Falham. **Step 3:** `run` ganha `return run_edit(argv[1..]) if argv[0] == 'edit'`; `run_edit` parseia as flags com `OptionParser`, converte o JSON com `symbolize_names` e `Float`. Atualizar o banner de uso.
- [ ] **Step 4:** Passam. Pronto para commit.

### Task 4: rotas web

**Files:** Modify `lib/exportify/web_server.rb`; Create `views/editar.html.erb` (esqueleto mínimo aqui, o conteúdo real é da Task 5); Test `test/exportify/web_server_test.rb`

**Interfaces:**
- Produces `GET /playlists/:p/faixas/:f/beats` → `200 {"beats":[...]}`; `404` se faixa não existe.
- Produces `GET /playlists/:p/faixas/:f/editar` → página (`200`) com locals `playlist_name`, `filename`, `track`, `duration_seconds`.
- Produces `POST /playlists/:p/faixas/:f/editar` (corpo JSON `{"segments":[{"start":0,"end":10}],"crossfade":2}`) → `202 {"job_id"}`; `422 {"error"}` para validação; `409 {"error"}` se o destino existe; `404` faixa ausente. O job roda `[RbConfig.ruby, EXPORTIFY_BIN, 'edit', filepath, "--segments=#{json}", "--crossfade=#{x}"]`.

- [ ] **Step 1: Testes** (padrão `with_server`; stub `Exportify::Analyzer.beats` e `Exportify::Jobs.start`):
  - `test_beats_endpoint` (`[0.5, 1.0]`), `test_beats_endpoint_empty` (`[]` → `{"beats":[]}`, 200).
  - `test_editar_page_ok` com faixa `O Brother 'x' & y - Z.mp3` (aspas e `&`; URL codificada) → 200.
  - `test_editar_unknown_track_404` e `test_editar_path_traversal_404` (`..%2F..%2Fetc` no lugar da faixa).
  - `test_post_editar_starts_job` (stub de `Library.read_tags` dá `duration_seconds: 30`; `Jobs.start` stubado recebe cmd contendo `'edit'`; resposta 202 com `job_id`).
  - `test_post_editar_invalid_422` (crossfade maior que um segmento; `Jobs.start` não é chamado).
  - `test_post_editar_conflict_409` (arquivo `... (Extended).mp3` já existe).
  - `test_post_editar_bad_json_422`.
- [ ] **Step 2:** Falham. **Step 3:** Rotas em `handle_request`/`handle_post`, reusando a decodificação por `URI.decode_www_form_component` e `Library.track`/`Library.playlist_dir`; a validação usa `Extender.validate` e `Extender.output_name`. JSON inválido → 422.
- [ ] **Step 4:** Passam; rubocop (o módulo já tem `Metrics/ModuleLength` desabilitado). Pronto para commit.

### Task 5: editor no navegador

**Files:** Modify `views/editar.html.erb`, `views/track.html.erb`, `public/style.css`; Create `public/editor.js`

**Interfaces:** Consumes as 3 rotas da Task 4 e `/library/<playlist>/<arquivo>` (áudio). Sem testes automatizados (spec: sem framework de JS); a verificação é manual, no Step 3.

- [ ] **Step 1: View e botão.** `track.html.erb`: botão "Editar" linkando para `.../editar`. `editar.html.erb`: breadcrumb de volta à faixa, `<canvas>` da waveform, controles — repetições N (≥ 1, padrão 1), crossfade (select 1/2/4/8 batidas, padrão 4), checkbox "Snap nas batidas" (marcado), play/pause, rótulo "Duração final", botão "Salvar versão estendida", área de log/erro; `data-*` com URL do áudio, URL de beats, URL de POST e duração. Tema e classes seguem o CSS atual (`btn`, `btn--primary`, `modal__error`).
- [ ] **Step 2: `editor.js`** (IIFE como `app.js`; inicializa em `turbo:load` só se o canvas do editor existir):
  1. `fetch` do áudio → `decodeAudioData`; picos por coluna do canvas; avisar se `duration > 900`.
  2. `fetch` das batidas; sem batidas → snap desmarcado e desabilitado.
  3. Arrasto no canvas define `[a, b]`; com snap, ambos vão para a batida mais próxima; playhead e batidas desenhados.
  4. Segmentos: `[{0,b}] + N × [{a,b}] + [{b,duração}]`; crossfade em segundos = batidas × (60 / BPM mediano das batidas); `finalDuration` = fórmula da Global Constraints, exibida ao vivo.
  5. Preview: uma função pura `schedule(segments, crossfade)` devolve, por segmento, `{srcStart, srcEnd, at, fadeIn, fadeOut}`; o play agenda um `AudioBufferSourceNode` + `GainNode` por segmento com rampas equal-power (`sin`/`cos` via `setValueCurveAtTime`); pausa cancela os nós.
  6. Salvar: `POST` JSON; em 202 faz poll de `/jobs/:id` a cada 1,5 s mostrando o log; ao `done`, lê a linha `Extended: <nome>` e troca o botão por link para `/playlists/<p>/faixas/<nome>`; em `error` ou 4xx mostra a mensagem.
- [ ] **Step 3: Verificação manual** (`bin/exportify web`, depois a skill `run`/browser): abrir uma faixa real; waveform e batidas aparecem; selecionar trecho com snap; "Duração final" bate com o arquivo salvo (±0,3 s); preview toca sem clique nas emendas; salvar gera `... (Extended).mp3` com capa e BPM nas tags; salvar de novo mostra o erro 409; faixa sem batidas abre com snap desligado. Pronto para commit.

### Task 6: documentação

**Files:** Modify `README.md`, `CHANGELOG.md`, `Makefile` (só se `make help` listar requisitos; ffmpeg já vem com o yt-dlp)

- [ ] Seção "Versão estendida" no README (como usar o editor, nome do arquivo gerado, que o `--sync` as preserva), nota de que `ffmpeg` é requisito, e entrada no CHANGELOG. Rodar `bundle exec rake test` e `bundle exec rubocop` completos — verdes. Pronto para commit.

---

## Self-review

- **Cobertura da spec:** botão/editor (T5), snap e batidas (T2/T4/T5), repetições e crossfade em batidas (T5), preview (T5), render/nome/tags/temp/409 (T2–T4), sync (T1), faixa longa e sem batidas (T5), mix fora de escopo.
- **Consistência de tipos:** `Extender.validate/final_duration/filter_graph/render/output_name` e `Analyzer.beats` têm a mesma assinatura em T2, T3 e T4; a linha `Extended: <nome>` é produzida em T3 e consumida em T5.
- **Nota:** a spec diz `--retag` "pula" extended; na verdade ele já só atua em nomes esperados da playlist, logo nada muda lá.
