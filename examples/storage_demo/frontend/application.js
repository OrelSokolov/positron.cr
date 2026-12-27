let root = null;

const result = () => document.getElementById('result');
function show(text) { result().innerHTML = '<pre>' + text + '</pre>'; }
function showErr(label, err) { show(label + ' failed: ' + err.message); }

async function useScratchDir() {
  try {
    const dir = await Positron.demo_root();
    root = await Positron.storage.resolve_pick(dir);
    if (!root) { show('resolve_pick refused: ' + dir); return; }
    await seedDemoFiles();
    await listRoot();
  } catch (err) { showErr('scratch dir', err); }
}

async function seedDemoFiles() {
  await Positron.seed_demo_files();
}

async function listRoot() {
  const entries = await Positron.storage.entries({ handle: root });
  if (entries == null) { show('entries refused for ' + root); return; }
  const lines = entries.map(e =>
    (e.dir ? 'D ' : 'F ') + e.name + (e.dir ? '' : '  (' + e.size + ' B)'));
  show(root + '\n' + (lines.length ? lines.join('\n') : '(empty)'));
}

async function pickFolder() {
  try {
    const tree = await Positron.storage.pick_folder();
    if (!tree) {
      show('pick_folder refused (desktops use real paths — Open scratch dir)');
      return;
    }
    root = await Positron.storage.resolve_pick(tree);
    if (!root) { show('resolve_pick refused the tree grant'); return; }
    await listRoot();
  } catch (err) { showErr('pick_folder', err); }
}

async function writeFile() {
  if (!root) { show('Open a root first.'); return; }
  try {
    const data = btoa('written from the storage demo at ' + new Date().toISOString());
    const ok = await Positron.storage.write_rel({
      handle: root, rel: 'demo/out.txt', data });
    show('write_rel demo/out.txt → ' + ok);
    await listRoot();
  } catch (err) { showErr('write', err); }
}

async function importFile() {
  if (!root) { show('Open a root first.'); return; }
  try {
    // Import the seeded todo.txt into a "copies" subfolder — the
    // collision-safe picked-file → folder copy.
    const stat = await Positron.storage.resolve({ handle: root, rel: 'todo.txt' });
    if (!stat) { show('seed first (Open scratch dir)'); return; }
    const dest = await Positron.storage.mkdir_rel({ handle: root, rel: 'copies' });
    const name = await Positron.storage.import_file({
      source: stat.handle, destDir: dest });
    show('import_file → ' + name + ' in copies/');
    await listRoot();
  } catch (err) { showErr('import', err); }
}
