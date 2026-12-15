/* Editor de versão estendida: waveform + batidas, preview Web Audio e envio do pedido de render.
 * Modelo: lista de segmentos [{start, end}] da original, emendados com crossfade (equal-power),
 * o mesmo contrato que o servidor entrega ao ffmpeg (acrossfade qsin). */
(function () {
  'use strict';

  var root = document.getElementById('editor');
  if (!root) return;

  var $ = function (id) { return document.getElementById(id); };
  var canvas = $('ed-canvas');
  var ui = {
    status: $('ed-status'), repeats: $('ed-repeats'), xfade: $('ed-xfade'), snap: $('ed-snap'),
    original: $('ed-original'), final: $('ed-final'), error: $('ed-error'),
    play: $('ed-play'), save: $('ed-save'), log: $('ed-log'), result: $('ed-result')
  };

  var MAX_SEGMENTS = 50;
  var ctx = null;          // AudioContext (criado no load para decodificar; retomado no play)
  var buffer = null;       // AudioBuffer da faixa
  var beats = [];          // segundos
  var period = 0.5;        // duração de uma batida (mediana); 0.5 s se não há batidas
  var sel = null;          // { a, b } em segundos
  var peaks = null;        // { width, data: Float32Array [min,max,...] }
  var playing = null;      // { sources, startedAt, plan, raf }
  var dragFrom = null;
  var saving = false;      // há um pedido de render em andamento
  var pollTimer = null;

  function fmt(seconds) {
    var total = Math.round(seconds);
    return Math.floor(total / 60) + ':' + ('0' + (total % 60)).slice(-2);
  }

  function showError(message) {
    ui.error.hidden = !message;
    ui.error.textContent = message || '';
  }

  // ---- modelo -----------------------------------------------------------

  // O servidor valida contra a duração que o mutagen lê; o navegador pode medir um pouco mais.
  function trackEnd() {
    var server = parseFloat(root.dataset.duration);
    return server > 0 ? Math.min(buffer.duration, server) : buffer.duration;
  }

  function crossfadeSeconds() { return parseInt(ui.xfade.value, 10) * period; }

  function segments() {
    if (!buffer || !sel) return [];
    var list = [{ start: 0, end: sel.b }];
    var n = Math.max(1, Math.min(16, parseInt(ui.repeats.value, 10) || 1));
    for (var i = 0; i < n; i++) list.push({ start: sel.a, end: sel.b });
    if (trackEnd() - sel.b > 0.05) list.push({ start: sel.b, end: trackEnd() });
    return list;
  }

  function finalDuration(list, xf) {
    var sum = list.reduce(function (acc, s) { return acc + (s.end - s.start); }, 0);
    return sum - xf * (list.length - 1);
  }

  // Mesmas regras do servidor (Extender.validate) para avisar antes de enviar.
  function problem(list, xf) {
    if (!list.length) return 'Arraste sobre a waveform para escolher o trecho a repetir.';
    if (list.length > MAX_SEGMENTS) return 'Segmentos demais.';
    var shortest = Math.min.apply(null, list.map(function (s) { return s.end - s.start; }));
    if (shortest <= xf) return 'O crossfade precisa ser menor que o menor trecho. Escolha um trecho maior ou um crossfade menor.';
    return null;
  }

  // Cronograma de reprodução: quando cada segmento começa e quanto dura cada fade.
  function schedule(list, xf) {
    var at = 0;
    return list.map(function (s, i) {
      var item = {
        srcStart: s.start, srcEnd: s.end, at: at,
        fadeIn: i > 0 ? xf : 0, fadeOut: i < list.length - 1 ? xf : 0
      };
      at += (s.end - s.start) - xf;
      return item;
    });
  }

  // Ganho de um segmento ao longo do tempo: sin (entrada) × cos (saída), um quarto de seno cada.
  function gainCurve(item) {
    var len = item.srcEnd - item.srcStart;
    var points = Math.max(2, Math.ceil(len * 100));
    var curve = new Float32Array(points);
    for (var i = 0; i < points; i++) {
      var t = (i / (points - 1)) * len;
      var g = 1;
      if (item.fadeIn && t < item.fadeIn) g *= Math.sin((t / item.fadeIn) * Math.PI / 2);
      if (item.fadeOut && t > len - item.fadeOut) g *= Math.cos(((t - (len - item.fadeOut)) / item.fadeOut) * Math.PI / 2);
      curve[i] = g;
    }
    return curve;
  }

  function refresh() {
    var list = segments();
    var xf = crossfadeSeconds();
    var issue = problem(list, xf);
    showError(list.length ? issue : null);
    ui.final.textContent = list.length && !issue ? fmt(finalDuration(list, xf)) : '—';
    ui.save.disabled = saving || !!issue || !buffer;
    ui.play.disabled = !!issue || !buffer;
    draw();
  }

  // ---- desenho ----------------------------------------------------------

  function computePeaks(width) {
    var data = buffer.getChannelData(0);
    var step = Math.max(1, Math.floor(data.length / width));
    var stride = Math.max(1, Math.floor(step / 64));
    var out = new Float32Array(width * 2);
    for (var x = 0; x < width; x++) {
      var min = 0;
      var max = 0;
      for (var i = x * step; i < (x + 1) * step && i < data.length; i += stride) {
        if (data[i] < min) min = data[i];
        if (data[i] > max) max = data[i];
      }
      out[x * 2] = min;
      out[x * 2 + 1] = max;
    }
    return { width: width, data: out };
  }

  function css(name) { return getComputedStyle(document.documentElement).getPropertyValue(name).trim(); }

  function draw(playheadSeconds) {
    if (!buffer) return;
    var dpr = window.devicePixelRatio || 1;
    var w = Math.max(1, Math.floor(canvas.clientWidth * dpr));
    var h = Math.floor(160 * dpr);
    if (canvas.width !== w) canvas.width = w;
    if (canvas.height !== h) canvas.height = h;
    if (!peaks || peaks.width !== w) peaks = computePeaks(w);

    var g = canvas.getContext('2d');
    var secondary = css('--text-secondary');
    var accent = css('--accent');
    var toX = function (t) { return (t / buffer.duration) * w; };
    var mid = (h - 14 * dpr) / 2;
    g.clearRect(0, 0, w, h);

    if (sel) {
      g.globalAlpha = 0.18;
      g.fillStyle = accent;
      g.fillRect(toX(sel.a), 0, toX(sel.b) - toX(sel.a), h);
      g.globalAlpha = 1;
    }

    g.fillStyle = secondary;
    for (var x = 0; x < w; x++) {
      var lo = peaks.data[x * 2];
      var hi = peaks.data[x * 2 + 1];
      g.fillRect(x, mid - hi * mid, 1, Math.max(1, (hi - lo) * mid));
    }

    g.strokeStyle = secondary;
    g.lineWidth = 1;
    beats.forEach(function (t, i) {
      var bx = Math.round(toX(t)) + 0.5;
      var tall = i % 4 === 0;
      g.globalAlpha = tall ? 0.9 : 0.5;
      g.beginPath();
      g.moveTo(bx, h - (tall ? 12 : 7) * dpr);
      g.lineTo(bx, h);
      g.stroke();
    });
    g.globalAlpha = 1;

    if (sel) {
      g.strokeStyle = accent;
      g.lineWidth = 2 * dpr;
      [sel.a, sel.b].forEach(function (t) {
        g.beginPath();
        g.moveTo(toX(t), 0);
        g.lineTo(toX(t), h);
        g.stroke();
      });
    }

    if (playheadSeconds != null) {
      g.strokeStyle = css('--text');
      g.lineWidth = 1.5 * dpr;
      g.beginPath();
      g.moveTo(toX(playheadSeconds), 0);
      g.lineTo(toX(playheadSeconds), h);
      g.stroke();
    }
  }

  // ---- seleção ----------------------------------------------------------

  function timeAt(event) {
    var rect = canvas.getBoundingClientRect();
    var t = ((event.clientX - rect.left) / rect.width) * buffer.duration;
    t = Math.max(0, Math.min(trackEnd(), t));
    if (ui.snap.checked && beats.length) {
      t = beats.reduce(function (best, b) { return Math.abs(b - t) < Math.abs(best - t) ? b : best; }, beats[0]);
    }
    return t;
  }

  canvas.addEventListener('pointerdown', function (event) {
    if (!buffer) return;
    stop();
    try { canvas.setPointerCapture(event.pointerId); } catch (e) { /* ponteiro sintético */ }
    dragFrom = timeAt(event);
  });
  canvas.addEventListener('pointermove', function (event) {
    if (dragFrom == null) return;
    var t = timeAt(event);
    sel = t === dragFrom ? null : { a: Math.min(dragFrom, t), b: Math.max(dragFrom, t) };
    refresh();
  });
  canvas.addEventListener('pointerup', function () { dragFrom = null; });

  [ui.repeats, ui.xfade, ui.snap].forEach(function (el) {
    el.addEventListener('input', function () { stop(); refresh(); });
  });
  var onResize = function () { draw(); };
  window.addEventListener('resize', onResize);

  // ---- preview ----------------------------------------------------------

  function stop() {
    if (!playing) return;
    cancelAnimationFrame(playing.raf);
    playing.sources.forEach(function (s) { try { s.stop(); } catch (e) { /* já terminou */ } });
    playing = null;
    ui.play.textContent = 'Ouvir resultado';
    draw();
  }

  function play() {
    var list = segments();
    var xf = crossfadeSeconds();
    if (problem(list, xf)) return;
    ctx.resume();
    var plan = schedule(list, xf);
    var t0 = ctx.currentTime + 0.08;
    var sources = plan.map(function (item) {
      var src = ctx.createBufferSource();
      var gain = ctx.createGain();
      src.buffer = buffer;
      src.connect(gain);
      gain.connect(ctx.destination);
      var len = item.srcEnd - item.srcStart;
      gain.gain.setValueCurveAtTime(gainCurve(item), t0 + item.at, len);
      src.start(t0 + item.at, item.srcStart, len);
      return src;
    });
    var last = plan[plan.length - 1];
    var total = last.at + (last.srcEnd - last.srcStart);
    sources[sources.length - 1].onended = function () { if (playing) stop(); };
    playing = { sources: sources, plan: plan, startedAt: t0, total: total, raf: 0 };
    ui.play.textContent = 'Parar';

    (function tick() {
      if (!playing) return;
      var t = ctx.currentTime - playing.startedAt;
      var pos = null;
      for (var i = playing.plan.length - 1; i >= 0; i--) {
        if (t >= playing.plan[i].at) { pos = playing.plan[i].srcStart + (t - playing.plan[i].at); break; }
      }
      draw(pos);
      playing.raf = requestAnimationFrame(tick);
    })();
  }

  ui.play.addEventListener('click', function () { if (playing) stop(); else play(); });

  // O Turbo troca a página sem recarregar: sem isto o áudio, o AudioContext, o buffer decodificado
  // (centenas de MB numa faixa longa) e os listeners continuariam vivos depois de sair do editor.
  function teardown() {
    stop();
    clearInterval(pollTimer);
    window.removeEventListener('resize', onResize);
    window.removeEventListener('pagehide', teardown);
    document.removeEventListener('turbo:before-cache', teardown);
    document.removeEventListener('turbo:before-render', teardown);
    if (ctx && ctx.state !== 'closed') ctx.close();
    buffer = null;
    peaks = null;
  }
  window.addEventListener('pagehide', teardown);
  document.addEventListener('turbo:before-cache', teardown);
  document.addEventListener('turbo:before-render', teardown);

  // ---- salvar -----------------------------------------------------------

  function poll(jobId) {
    pollTimer = setInterval(function () {
      fetch('/jobs/' + jobId)
        .then(function (r) { return r.json(); })
        .then(function (data) {
          ui.log.textContent = data.log.join('\n');
          if (data.status === 'done') {
            clearInterval(pollTimer);
            var match = data.log.join('\n').match(/^Extended: (.+)$/m);
            ui.result.hidden = false;
            ui.result.textContent = '';
            if (match) {
              var link = document.createElement('a');
              link.href = root.dataset.trackBase + encodeURIComponent(match[1]);
              link.textContent = 'Abrir ' + match[1];
              ui.result.appendChild(link);
            } else {
              ui.result.textContent = 'Versão estendida salva na playlist.';
            }
          } else if (data.status === 'error') {
            clearInterval(pollTimer);
            saving = false;
            refresh();
            showError(data.log[data.log.length - 1] || 'Falha ao gerar a versão estendida.');
          }
        });
    }, 1500);
  }

  ui.save.addEventListener('click', function () {
    if (saving) return;
    stop();
    var list = segments();
    var xf = crossfadeSeconds();
    if (problem(list, xf)) return;
    saving = true;
    ui.save.disabled = true;
    showError(null);
    ui.log.hidden = false;
    ui.log.textContent = 'Enviando…';
    fetch(root.dataset.saveUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ segments: list, crossfade: xf })
    })
      .then(function (r) {
        return r.json().then(function (data) {
          if (!r.ok) throw new Error(data.error || 'Falha ao iniciar.');
          return data;
        });
      })
      .then(function (data) { poll(data.job_id); })
      .catch(function (err) {
        saving = false;
        refresh();
        ui.log.hidden = true;
        showError(err.message);
      });
  });

  // ---- carga ------------------------------------------------------------

  function load() {
    var Ctx = window.AudioContext || window.webkitAudioContext;
    if (!Ctx) { ui.status.textContent = 'Este navegador não suporta Web Audio.'; return; }
    ctx = new Ctx();

    Promise.all([
      fetch(root.dataset.audioUrl).then(function (r) { return r.arrayBuffer(); }).then(function (ab) { return ctx.decodeAudioData(ab); }),
      fetch(root.dataset.beatsUrl).then(function (r) { return r.json(); }).catch(function () { return { beats: [] }; })
    ]).then(function (results) {
      buffer = results[0];
      beats = results[1].beats || [];
      if (beats.length > 1) {
        var gaps = [];
        for (var i = 1; i < beats.length; i++) if (beats[i] > beats[i - 1]) gaps.push(beats[i] - beats[i - 1]);
        gaps.sort(function (a, b) { return a - b; });
        if (gaps.length) period = gaps[Math.floor(gaps.length / 2)];
      }
      if (!beats.length) {
        ui.snap.checked = false;
        ui.snap.disabled = true;
      }
      ui.original.textContent = fmt(buffer.duration);
      ui.status.textContent = beats.length
        ? Math.round(60 / period) + ' BPM detectados · ' + beats.length + ' batidas'
        : 'Nenhuma batida detectada: o encaixe está desligado e o crossfade usa 0,5 s por batida.';
      refresh();
    }).catch(function () {
      ui.status.textContent = 'Não foi possível carregar o áudio desta faixa.';
    });
  }

  ui.status.textContent = 'Carregando áudio… faixas com mais de 15 min podem demorar.';
  load();
})();
