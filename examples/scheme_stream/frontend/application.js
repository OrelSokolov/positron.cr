// Scheme-streaming demo frontend: fetch('live') over the custom
// scheme, the body consumed chunk-by-chunk through a ReadableStream
// reader — backpressure is inherent (the host produces the next chunk
// only after the reader consumed the previous one), and AbortController
// cancels the producer host-side.

(function () {
  "use strict";

  var els = {
    start: document.getElementById("start"),
    stop: document.getElementById("stop"),
    stats: document.getElementById("stats"),
    out: document.getElementById("out")
  };

  var ctl = null;
  var reading = false;
  var fetchSeq = 0; // cache-buster: WebKit may serve custom-scheme
                    // fetches from its HTTP cache otherwise (the
                    // camera demo's ?n= trick)

  // Progress reports to the backend console (the demo.report command
  // STDERR-logs them) — the bridge and the stream working together.
  function report(state, chunks, lines, bytes) {
    if (window.Positron && Positron.call) {
      Positron.call("demo.report", { state: state, chunks: chunks, lines: lines, kib: +(bytes / 1024).toFixed(1) })
        .catch(function () {});
    }
  }

  report("boot", 0, 0, 0);

  function setStats(text) {
    els.stats.textContent = text;
  }

  els.start.addEventListener("click", function () {
    if (reading) return;
    reading = true;
    ctl = new AbortController();
    els.start.disabled = true;
    els.stop.disabled = false;
    els.out.textContent = "";
    setStats("соединяемся…");

    var started = performance.now();
    var chunks = 0;
    var bytes = 0;
    var lines = 0;
    var dec = new TextDecoder();

    fetch("live?n=" + (++fetchSeq), { signal: ctl.signal }).then(function (res) {
      if (!res.ok || !res.body || !res.body.getReader) {
        throw new Error("нет ReadableStream в ответе (HTTP " + res.status + ")");
      }
      var reader = res.body.getReader();

      function pump() {
        return reader.read().then(function (r) {
          if (r.done) {
            var secs = (performance.now() - started) / 1000;
            reading = false;
            els.start.disabled = false;
            els.stop.disabled = true;
            setStats("готово: " + lines + " строк / " + chunks + " чанков / " +
                     (bytes / 1024).toFixed(1) + " КиБ за " + secs.toFixed(2) + " с" +
                     " (" + (bytes / 1024 / secs).toFixed(1) + " КиБ/с)");
            report("done", chunks, lines, bytes);
            return;
          }
          chunks++;
          bytes += r.value.byteLength;
          var text = dec.decode(r.value);
          lines += (text.match(/\n/g) || []).length;
          els.out.textContent = text + els.out.textContent;
          if (els.out.textContent.length > 4000) {
            els.out.textContent = els.out.textContent.slice(0, 4000);
          }
          if (chunks % 200 === 1) report("progress", chunks, lines, bytes);
          if (chunks % 20 === 1) {
            var secs = (performance.now() - started) / 1000;
            setStats("читаем: " + chunks + " чанков / " + lines + " строк / " +
                     (bytes / 1024).toFixed(1) + " КиБ (" +
                     (bytes / 1024 / secs).toFixed(1) + " КиБ/с)");
          }
          return pump();
        });
      }

      return pump();
    }).catch(function (e) {
      reading = false;
      els.start.disabled = false;
      els.stop.disabled = true;
      setStats(e.name === "AbortError"
        ? "стрим отменён (" + chunks + " чанков получено)"
        : "ошибка: " + (e.message || e.name));
      report("error: " + (e.message || e.name), chunks, lines, bytes);
    });
  });

  els.stop.addEventListener("click", function () {
    if (ctl) ctl.abort();
  });

  // Progress reports to the backend console (the demo.report command
  // STDERR-logs them) — the bridge and the stream working together.
  function report(state, chunks, lines, bytes) {
    if (window.Positron && Positron.call) {
      Positron.call("demo.report", { state: state, chunks: chunks, lines: lines, kib: +(bytes / 1024).toFixed(1) })
        .catch(function () {});
    }
  }

  // #autostart (hash or ?autostart query): begin streaming on load —
  // also the smoke-test entry.
  if (location.search.indexOf("autostart") >= 0 ||
      location.hash.indexOf("autostart") >= 0) {
    els.start.click();
  }
})();
