let sampleId = 0;
let micId = 0;
let micTimer = null;
let loopId = 0;

const result = () => document.getElementById('result');
function show(text) { result().innerHTML = '<pre>' + text + '</pre>'; }
function showErr(label, err) {
  show(label + ' failed: ' + err.message +
    (Positron.audio ? '\nlast_error: ' + JSON.stringify(Positron.audio.last_error()) : ''));
}

async function playBeep() {
  try {
    const ok = await Positron.audio.play(await Positron.beep_path_command());
    show('audio.play → ' + ok);
    showStop();
  } catch (err) { showErr('audio.play', err); }
}

async function playLoop() {
  try {
    const res = await Positron.audio.play_stream(await Positron.beep_path_command(), { loop: true, bus: 'demo' });
    loopId = res ? res.id : 0;
    show('audio.play_stream → id=' + loopId + ' (looped, bus "demo")');
    showStop();
  } catch (err) { showErr('audio.play_stream', err); }
}

function showStop() {
  document.getElementById('stopBtn').style.display = '';
}

async function stopAll() {
  try {
    await Positron.audio.stop_all();
    loopId = 0;
    show('audio.stop_all');
  } catch (err) { showErr('audio.stop_all', err); }
}

async function loadSample() {
  try {
    const res = await Positron.audio.sample_load(await Positron.beep_path_command());
    if (res && res.id) {
      sampleId = res.id;
      document.getElementById('sampleBtn').style.display = '';
      show('sample loaded → id=' + sampleId + ' (decoded once, replay-cheap)');
    } else {
      show('sample_load refused');
    }
  } catch (err) { showErr('audio.sample_load', err); }
}

async function playSample() {
  try {
    const res = await Positron.audio.sample_play(sampleId, { volume: 0.8 });
    show('sample_play → ' + (res ? 'id=' + res.id : 'refused'));
  } catch (err) { showErr('audio.sample_play', err); }
}

async function setMaster(percent) {
  try {
    await Positron.audio.master_volume(Number(percent) / 100);
  } catch (err) { /* silent — the slider keeps dragging */ }
}

async function toggleMic() {
  const btn = document.getElementById('micBtn');
  if (micId) {
    clearInterval(micTimer);
    micTimer = null;
    try { await Positron.microphone.close({ id: micId }); } catch (err) {}
    micId = 0;
    document.getElementById('level').style.width = '0%';
    btn.textContent = 'Open microphone';
    show('microphone closed');
    return;
  }
  try {
    const res = await Positron.microphone.open({ sampleRate: 48000, channels: 1 });
    if (!res) {
      show('microphone.open refused' +
        '\nlast_error: ' + JSON.stringify(Positron.microphone.last_error()) +
        '\n(macOS: run from a bundled .app — a bare binary inherits the terminal TCC identity)');
      return;
    }
    micId = res.id;
    btn.textContent = 'Close microphone';
    show('microphone open → id=' + res.id + ' @' + res.sampleRate + 'Hz');
    micTimer = setInterval(readLevel, 100);
  } catch (err) { showErr('microphone.open', err); }
}

async function readLevel() {
  if (!micId) return;
  try {
    const res = await Positron.microphone.read({ id: micId });
    if (res.frames > 0 && res.data) {
      // Decode the f32 PCM and show a simple RMS level meter.
      const bytes = atob(res.data);
      let sum = 0;
      const count = bytes.length / 4;
      for (let i = 0; i < count; i++) {
        const b = bytes.charCodeAt(i * 4) | (bytes.charCodeAt(i * 4 + 1) << 8) |
                  (bytes.charCodeAt(i * 4 + 2) << 16) | (bytes.charCodeAt(i * 4 + 3) << 24);
        const f = b / 2147483648; // reinterpret as f32 via int32
        const v = Math.abs(f);
        if (v < 1) sum += v * v;
      }
      const rms = Math.sqrt(sum / count);
      const pct = Math.min(100, Math.round(rms * 300));
      document.getElementById('level').style.width = pct + '%';
    }
  } catch (err) {
    clearInterval(micTimer);
    micTimer = null;
  }
}

// Boot: probe the surface and hide the panel where the engine is absent.
(async () => {
  if (typeof Positron.audio === 'undefined' ||
      typeof Positron.microphone === 'undefined') {
    document.getElementById('panel').style.display = 'none';
    document.getElementById('unsupported').style.display = '';
    return;
  }
  const supported = await Positron.audio.supported();
  show(supported
    ? 'Native audio ready — click Play chime.'
    : 'No audio runner installed (audio.* is an honest no-op).');
})();
