# Editor de versão estendida — design

## Intenção
Depois de baixar uma playlist, o usuário quer editar as faixas à mão: gerar uma **versão estendida** (alongar uma música repetindo um trecho, sem corte brusco). Inspirado no "Edit" do audjust.com, mas manual: o usuário vê a waveform com as batidas, escolhe o trecho, ouve o preview e só então salva.
Fase seguinte (fora deste design): **mix** — sequência de faixas com transições, reaproveitando waveform, batidas e render daqui.

## Goals
- Na página da faixa, um botão "Editar" abre um editor com waveform, batidas marcadas e playhead.
- O usuário seleciona um trecho (com snap nas batidas) e define quantas vezes repeti-lo; vê a duração final.
- Preview instantâneo no navegador, incluindo os crossfades das emendas.
- "Salvar" renderiza um MP3 novo, `<Título> (Extended).mp3`, na mesma pasta da playlist, com as tags da original (título com sufixo ` (Extended)`; BPM e key mantidos).
- Tudo que existe hoje continua igual.

## Non-goals (v1)
- Mix/transições entre faixas (fase 2).
- Encurtar/cortar trechos, vários trechos repetidos, EQ, pitch, reverb.
- Sugestões automáticas de trecho (o usuário escolheu manual).
- Detecção de compasso/downbeat: assumimos 4 batidas por compasso e o usuário ajusta no olho.

## Anti-goals
- Nunca sobrescrever ou alterar o MP3 original.
- Não adicionar dependência de JS nem etapa de build (o front é ERB + JS puro).

## Constraints
- Stack: Ruby/WEBrick, ERB, `public/app.js`, `ffmpeg` (já instalado; `yt-dlp` já depende dele), `aubio` e mutagen (já usados).
- Caminhos de arquivo seguem o padrão existente: o nome da faixa precisa estar em `Dir.children` da pasta da playlist.
- Render longo roda como job (`Jobs` + modal de job já existentes).

## Approaches considerados
- **A) Preview no navegador (Web Audio) + render no ffmpeg — escolhido.** Preview imediato, o que a edição manual de ouvido exige. Custo: mais JS, e o preview precisa soar como o render.
- B) Formulário + preview renderizado no servidor. Quase sem JS, mas cada preview leva segundos.
- C) Exportar batidas/BPM para um DAW. Barato, mas não entrega edição no app.

## Design
**Modelo de edição:** uma lista de segmentos `[{start, end}]` em segundos da faixa original, tocados em ordem, mais `crossfade` em segundos. O editor gera: `[0, b]`, `N × [a, b]`, `[b, fim]` para um trecho `[a, b]` repetido N vezes além da passagem original. O render recebe só essa lista, então a fase 2 (mix) reaproveita o mesmo contrato.

**Batidas:** `Analyzer.beats(filepath)` expõe os timestamps que `detect_bpm` já extrai do `aubio tempo` (extrair, sem rodar duas vezes o código). Endpoint `GET /playlists/:p/faixas/:f/beats` devolve `{ beats: [...] }`.

**Editor (`GET /playlists/:p/faixas/:f/editar`):** view nova + JS em `public/`. Decodifica o MP3 de `/library/...` com `decodeAudioData`, desenha os picos num canvas e marca as batidas. Seleção por arrasto com snap na batida mais próxima (desligável). Controles: repetições (N), crossfade (em batidas, padrão 1 compasso = 4), play/pause do preview. Preview agenda `AudioBufferSource` por segmento com rampa de ganho (equal-power) nas emendas.

**Render:** subcomando de CLI `exportify edit <arquivo> --segments=<json> --crossfade=<s>` (segue o padrão de `--retag`/`--sync`). Monta um `filter_complex` com `atrim`/`asetpts` por segmento e `acrossfade` em cadeia (curvas `qsin`, para casar com o preview), codifica em MP3 e copia as tags com mutagen. `POST /playlists/:p/faixas/:f/editar` valida o payload, inicia o job e devolve `job_id`.

**Validação (limite de confiança):** segmentos com `0 <= start < end <= duração`, crossfade menor que o menor segmento, no máximo ~50 segmentos, nome de arquivo dentro da playlist, arquivo de destino ainda inexistente (409 se existir).

**Testes:** minitest, no estilo atual. `Analyzer.beats` com stub do `aubio`. Montagem do comando ffmpeg testada como string. Um teste de render real com senoide gerada pelo ffmpeg, pulado se não houver ffmpeg: confere a duração do resultado ≈ soma dos segmentos menos os crossfades. Endpoints no `web_server_test.rb`. O JS não ganha framework de teste (checagem manual).

## Decisões minhas (revisáveis)
- Sufixo ` (Extended)`, alinhado à busca de versões estendidas já existente.
- Existente → 409, sem sobrescrever.
- Picos calculados no navegador, não no servidor.
- Re-encode em MP3 de alta qualidade (`-q:a 0`); a perda de geração é aceita.
- Snap nas batidas ligado por padrão, porque o `aubio` erra um pouco e o usuário precisa poder desligar.

## Decisões acrescentadas após a revisão (minhas, revisáveis)
- **`--sync` e `--retag` não tocam nas extended.** Hoje o `--sync` apaga todo `*.mp3` que não seja um "Artista - Título.mp3" esperado. Ele passa a ignorar nomes terminando em ` (Extended).mp3`, e o `--retag` também os pula. Sem isso, o próximo sync apagaria as edições do usuário. É o único ponto em que a feature muda um comportamento existente, e precisa de teste.
- **Nome do arquivo:** `Artista - Título (Extended).mp3`, usando `Downloader.sanitize`, igual aos downloads. A checagem de colisão (409) usa esse nome. As extended aparecem na listagem da playlist como faixas normais.
- **Crossfade em batidas inteiras** (a UI só oferece 1, 2, 4 ou 8 batidas), para o loop não sair da grade. Cada repetição dura `(b−a) − crossfade`, e a "duração final" da UI usa a mesma fórmula do render.
- **Tags:** o render copia todos os frames ID3 da original (inclusive capa e os TBPM/TKEY) e só muda o título, acrescentando ` (Extended)`. BPM e key não são reanalisados.
- **Resultado do job:** o ffmpeg grava num arquivo temporário e só renomeia ao terminar; se falhar, o temporário é removido. O rename não sobrescreve, o que cobre a corrida entre dois jobs com o mesmo destino. Ao concluir, o modal oferece link para a faixa nova.
- **Faixas longas:** acima de ~15 min o editor avisa que o carregamento pode ser lento. Sem fallback no servidor.
- **Sem batidas detectadas:** o editor abre com o snap desligado.

## Deixado ao construtor
Estrutura interna do JS e do CSS (seguindo o tema atual), nomes de funções, atualização do README/CHANGELOG e `make help`, e a mensagem de erro para ffmpeg ausente.
