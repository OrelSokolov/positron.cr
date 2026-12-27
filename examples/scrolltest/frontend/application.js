// Pull the dataset from the Crystal host and render it as one table.
async function init() {
  const tbody = document.getElementById('tbody');
  const meta = document.getElementById('meta');
  const statusbar = document.getElementById('statusbar');
  const scroll = document.getElementById('tableScroll');

  const fail = function(msg) {
    meta.textContent = 'error: ' + msg;
    statusbar.textContent = 'error: ' + msg;
  };

  if (typeof Positron === 'undefined') {
    fail('Positron runtime missing');
    return;
  }
  if (typeof PositronBridge === 'undefined') {
    fail('PositronBridge missing');
    return;
  }

  const t0 = performance.now();
  let rows;
  try {
    rows = await Positron.call('rows', {});
  } catch (e) {
    fail('command rejected: ' + (e && e.message ? e.message : String(e)));
    return;
  }
  if (!Array.isArray(rows)) {
    fail('unexpected response: ' + JSON.stringify(rows).slice(0, 200));
    return;
  }
  const tFetch = performance.now() - t0;

  // Build a single HTML string — one DOM update for the whole table.
  const parts = [];
  for (const row of rows) {
    parts.push(
      '<tr>' +
      '<td class="num">' + row.id + '</td>' +
      '<td>' + row.name + '</td>' +
      '<td>' + row.category + '</td>' +
      '<td class="num">' + row.value.toFixed(2) + '</td>' +
      '<td class="status ' + row.status + '">' + row.status + '</td>' +
      '<td>' + row.updated + '</td>' +
      '</tr>'
    );
  }
  tbody.innerHTML = parts.join('');

  const tRender = performance.now() - t0 - tFetch;
  meta.textContent = rows.length.toLocaleString() + ' rows from the Crystal host';
  statusbar.textContent =
    'fetched in ' + Math.round(tFetch) + ' ms · rendered in ' + Math.round(tRender) + ' ms · scroll ▼';

  scroll.addEventListener('scroll', function() {
    const max = scroll.scrollHeight - scroll.clientHeight;
    const pct = max > 0 ? Math.round(scroll.scrollTop / max * 100) : 0;
    statusbar.textContent = 'scrolled to ' + pct + '% · row ~' +
      Math.min(rows.length, Math.max(1, Math.round(scroll.scrollTop / 28) + 2)).toLocaleString() +
      ' of ' + rows.length.toLocaleString();
  }, { passive: true });
}

init();
