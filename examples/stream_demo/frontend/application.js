// Streaming demo: POST /demo/start opens a host-side Positron::Stream
// and answers with its id; chunks arrive as stream.chunk events which
// the facade buffers per id. Positron.stream.post claims the stream
// (replaying anything that arrived before the promise resolved) and
// returns the handle with onChunk / onDone / onError / cancel.

function $(id) { return document.getElementById(id); }

var current = null;

function stop(status) {
  $('status').textContent = status;
  current = null;
  $('start').disabled = false;
  $('cancel').disabled = true;
}

$('start').onclick = function () {
  if (current) return;
  $('start').disabled = true;
  $('cancel').disabled = false;
  $('out').textContent = '';
  $('status').textContent = 'стрим запущен…';

  Positron.stream.post('/demo/start', { delay: 60 }).then(function (s) {
    current = s;
    s.onChunk(function (chunk) {
      $('out').textContent += chunk.text;
    });
    s.onDone(function (result) {
      stop(result.canceled ? 'стрим отменён' : 'стрим завершён');
    });
    s.onError(function (error) {
      stop('ошибка стрима: ' + error);
    });
  }, function (err) {
    stop('ошибка запуска: ' + err);
  });
};

$('cancel').onclick = function () {
  if (current) current.cancel();
};
