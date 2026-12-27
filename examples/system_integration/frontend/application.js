let wakeHeld = false;

// Show a command's result in the card's result panel.
async function call(label, fn) {
  const result = document.getElementById('result');
  result.innerHTML = '<pre>…</pre>';
  try {
    const value = await fn();
    result.innerHTML = '<pre>' + label + ' → ' + JSON.stringify(value, null, 1) + '</pre>';
  } catch (err) {
    result.innerHTML = '<pre style="color:#e01b24">' + label + ' failed: ' + err.message + '</pre>';
  }
}

async function toggleWake() {
  const btn = document.getElementById('wakeBtn');
  if (wakeHeld) {
    await Positron.wake_lock.release();
    wakeHeld = false;
    btn.textContent = 'Wake lock: off';
  } else {
    const ok = await Positron.wake_lock.acquire('system_integration demo');
    wakeHeld = ok === true;
    btn.textContent = 'Wake lock: ' + (wakeHeld ? 'on' : 'refused');
  }
}

let badgeCount = 0;
async function badgeCycle() {
  const result = document.getElementById('result');
  badgeCount = badgeCount >= 3 ? 0 : badgeCount + 1;
  const supported = await Positron.badge.supported();
  const ok = await Positron.badge.set(badgeCount);
  result.innerHTML = '<pre>badge.set(' + badgeCount + ') → ' + ok +
    ' (supported: ' + supported + ')</pre>';
}

async function readTheme() {
  const result = document.getElementById('result');
  try {
    const info = await Positron.theme.get_info();
    document.body.setAttribute('data-theme', info.mode);
    result.innerHTML = '<pre>' + [
      'mode:           ' + info.mode,
      'accent_color:   ' + (info.accent_color || 'unknown'),
      'high_contrast:  ' + info.high_contrast,
      'reduced_motion: ' + info.reduced_motion,
    ].join('\n') + '</pre>';
  } catch (err) {
    result.innerHTML = '<pre style="color:#e01b24">' + err.message + '</pre>';
  }
}

readTheme();
