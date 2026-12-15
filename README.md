# Exportify

Downloads a Spotify playlist as MP3 files with proper ID3 tags (title, artist, album, year, track number, genre).

## Requirements

- Ruby 3.3+
- [yt-dlp](https://github.com/yt-dlp/yt-dlp) — `brew install yt-dlp`
- Python 3 + [mutagen](https://mutagen.readthedocs.io/) — `pip3 install mutagen`
- [ffmpeg](https://ffmpeg.org/) — editor de versão estendida (já é usado pelo yt-dlp) — `brew install ffmpeg`
- [keyfinder-cli](https://github.com/EvanPurkhiser/keyfinder-cli) e
  [aubio](https://aubio.org/) — detecção de tonalidade (key) e BPM —
  `brew install keyfinder-cli aubio`
- A Spotify Developer application
- Para playlists ou vídeos únicos do YouTube/YouTube Music não é necessária nenhuma credencial adicional — só o `yt-dlp`.

## Setup

1. Crie um app em [developer.spotify.com](https://developer.spotify.com/dashboard).
2. Adicione `http://127.0.0.1:8888/callback` como Redirect URI nas configurações do app.
3. Instale as dependências:

```sh
make install
```

Isso verifica a versão do Ruby, instala o yt-dlp (via Homebrew no macOS ou apt no Linux), instala o mutagen (Python), instala o keyfinder-cli e o aubio (para BPM/key) e roda `bundle install`. Cada etapa pode ser rodada isoladamente (`make check-ruby`, `make install-yt-dlp`, `make install-mutagen`, `make install-analysis`, `make bundle`) — veja `make help` para a lista completa. Se preferir instalar manualmente, veja a seção [Requirements](#requirements) acima.

4. Execute o setup interativo:

```sh
bin/exportify init
```

```
=== Exportify Setup ===

Diretório principal [musics]: ~/Music
Spotify Client ID: <seu client id>
Spotify Client Secret: ████████

Configuração salva em ~/.exportify
```

As credenciais e o diretório ficam salvos em `~/.exportify` (permissão `600`). Para reconfigurar qualquer campo, execute `init` novamente — Enter em branco mantém o valor atual.

> **Alternativa:** as variáveis de ambiente `SPOTIFY_CLIENT_ID` e `SPOTIFY_CLIENT_SECRET` têm prioridade sobre o arquivo de configuração, útil em ambientes de CI.

## Usage

### Baixar uma playlist

```sh
bin/exportify https://open.spotify.com/playlist/<playlist_id>
```

Os arquivos são organizados em subdiretórios pelo nome da playlist:

```
musics/
  Rock dos Anos 80/
    Queen - Bohemian Rhapsody.mp3
    David Bowie - Heroes.mp3
  Trap Brasil/
    ...
```

Faixas que já existem no disco são ignoradas automaticamente. Rodar o comando novamente após adicionar músicas à playlist baixa apenas as novas.

### Baixar uma playlist do YouTube ou YouTube Music

```sh
exportify https://www.youtube.com/playlist?list=<id>
exportify https://music.youtube.com/playlist?list=<id>
```

Para playlists privadas, use `--browser` para reaproveitar os cookies de um navegador logado no YouTube:

```sh
exportify https://www.youtube.com/playlist?list=<id> --browser=chrome
```

Quando o vídeo tem metadado oficial (YouTube Music / Content ID), artista, álbum e ano são extraídos diretamente; caso contrário, o artista é extraído do padrão `"Artista - Título"` no título do vídeo (com fallback para o nome do canal), e o nome da playlist é usado como álbum. O campo gênero sempre fica em branco (o YouTube não expõe esse dado). As flags `--retag` e `--sync` funcionam da mesma forma que para playlists do Spotify.

> **Nota:** para obter esses metadados completos, a busca da playlist não usa mais o modo "flat" do yt-dlp, o que torna a listagem de playlists grandes (centenas de faixas) mais lenta — o yt-dlp precisa resolver os metadados de cada vídeo antes de começar a baixar.

### Baixar um vídeo único do YouTube (com capítulos)

```sh
exportify "https://www.youtube.com/watch?v=<id>"
```

Se o vídeo tiver capítulos declarados (comum em mixes e compilações, onde cada capítulo marca o início de uma música), o exportify baixa o vídeo uma única vez e separa automaticamente em um MP3 por capítulo, com artista extraído do título do capítulo (padrão `"Artista - Título"`, com fallback para o canal) e álbum = título do vídeo. Sem capítulos, baixa como uma faixa única. As flags `--retag`, `--sync` e `--browser` funcionam da mesma forma que para playlists.

### Sincronização bidirecional

Para remover do disco as músicas que foram retiradas da playlist:

```sh
bin/exportify https://open.spotify.com/playlist/<playlist_id> --sync
```

### Regravar tags ID3

Para atualizar as tags dos arquivos já baixados sem rebaixar:

```sh
bin/exportify https://open.spotify.com/playlist/<playlist_id> --retag
```

### Usar o nome da playlist em vez da URL

Todo download grava um `.exportify.json` dentro da pasta da playlist, com a URL de origem, a origem
(`spotify`, `youtube`, `youtube_video`), o nome original e a data da última sincronização:

```json
{
  "url": "https://open.spotify.com/playlist/4xFRymXBprhoyr25uvyp0U",
  "source": "spotify",
  "name": "Deep House 2026",
  "synced_at": "2026-08-14T20:15:03Z"
}
```

Com isso, `--sync` e `--retag` aceitam o nome da pasta da playlist no lugar da URL:

```sh
bin/exportify "Deep House 2026" --sync
bin/exportify "Deep House 2026" --retag
```

Playlists baixadas antes dessa versão não têm o arquivo: rode uma vez com a URL para gerá-lo.
Parâmetros de rastreamento da URL do Spotify (`?si=...`) são descartados antes de salvar.

### Analisar BPM e tonalidade (key)

Faixas novas já saem analisadas no download (BPM em `TBPM`, key em `TKEY`).
Para desligar a análise pontualmente:

```sh
exportify <url> --no-analyze
```

Para analisar faixas já baixadas (acervo antigo):

```sh
exportify analyze "Nome da Playlist"   # uma playlist
exportify analyze --all                # todas as playlists
```

Faixas que já têm BPM e key são puladas. Use `--reanalyze` para recalcular:

```sh
exportify analyze --all --reanalyze
```

A tonalidade é exibida no app web em notação Camelot (ex.: `128 · 8A`),
usada para mixagem harmônica.

### Visualizar playlists baixadas (app web)
### Visualizar e gerenciar playlists pelo app web

Para navegar pelas playlists e músicas já baixadas em um painel web:

```sh
bin/exportify web
```

Abre um servidor local em `http://localhost:4567` com a lista de playlists,
as faixas de cada uma e os detalhes (tags ID3, duração, tamanho) com player
de áudio. Para usar outra porta:

```sh
bin/exportify web --port 8080
```

Pela interface também é possível:

- **Nova playlist** — colar uma URL do Spotify ou YouTube/YouTube Music na
  home e baixar sem usar o terminal.
- **Sincronizar** — na página de uma playlist já baixada, busca faixas
  novas e remove do disco as que saíram da playlist (equivalente a
  `--sync`).
- **Retag** — regrava as tags ID3 dos arquivos existentes sem rebaixar
  (equivalente a `--retag`).

- **Criar versão estendida** — na página de uma faixa, abre um editor com a
  waveform e as batidas. Arraste para escolher o trecho a repetir, defina as
  repetições e o crossfade (em batidas), ouça o resultado no navegador e
  salve. O arquivo novo, `Artista - Título (Extended).mp3`, fica na mesma
  playlist com as tags da original (o título ganha o sufixo ` (Extended)`); o
  original nunca é alterado. Requer `ffmpeg`; as batidas vêm do `aubio`
  (sem ele o editor abre com o encaixe desligado). O `--sync` preserva os
  arquivos `(Extended)`.

Também funciona pelo terminal:

```sh
bin/exportify edit "musics/Playlist/Artista - Título.mp3" \
  --segments='[{"start":0,"end":60},{"start":30,"end":60},{"start":60,"end":210}]' \
  --crossfade=2
```

Cada ação roda `bin/exportify` como subprocesso e mostra o progresso em um
modal com o mesmo log exibido no terminal. O CLI continua funcionando
normalmente para quem preferir o terminal.

## Desenvolvimento

```sh
bundle exec rake test      # testes
bundle exec rubocop        # lint
bundle exec bundler-audit check --update  # vulnerabilidades em dependências
```

O CI roda os três automaticamente a cada push.

## Release

Para publicar uma nova versão no RubyGems:

1. Atualize `lib/exportify/version.rb`
2. Crie e faça push da tag:

```sh
git tag v1.0.0
git push --tags
```

O workflow de release dispara automaticamente e publica a gem. Requer o secret `RUBYGEMS_API_KEY` configurado em Settings → Secrets → Actions do repositório.

Veja o [CHANGELOG.md](CHANGELOG.md) para o histórico de versões.

## Notas

- O token OAuth é cacheado em `~/.exportify_token.json` e renovado automaticamente quando expira. Se a sessão for revogada, o arquivo é removido e um novo login é solicitado.
- Playlists de artistas oficiais ou gravadoras podem retornar erro 403 — isso é uma restrição da API do Spotify para apps de terceiros sem acesso estendido.
- A dependência `webrick` (usada só para o servidor local de callback OAuth do login com Spotify) tem uma vulnerabilidade conhecida sem patch disponível ainda ([CVE-2026-38969](https://nvd.nist.gov/vuln/detail/CVE-2026-38969), request smuggling). O risco prático é baixo aqui: o servidor roda só em `127.0.0.1`, atende uma única requisição do próprio navegador do usuário durante o login, e não fica atrás de nenhum proxy — não há a cadeia proxy→backend que esse tipo de ataque explora. Reavaliar quando uma versão corrigida do `webrick` for lançada.
