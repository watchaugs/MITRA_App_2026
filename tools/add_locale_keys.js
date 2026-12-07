// ═══════════════════════════════════════════════════════════════════════════
// Merge a MITRA "strings" pack into the app's bundled locale files.
//
//   node tools/add_locale_keys.js <pack.json>            (dry run: shows changes)
//   node tools/add_locale_keys.js <pack.json> --write    (writes the files)
//
// For each language in the pack, adds (or updates) its keys in
// assets/locales/<lang>.json. Existing keys keep their order; new keys go at
// the end. Files are written in the same format they already use
// (2-space JSON, trailing newline kept). consent_*.json files are not touched.
// Run from the app repo root.
// ═══════════════════════════════════════════════════════════════════════════
const fs = require('fs');
const path = require('path');

const [packPath, flag] = process.argv.slice(2);
const write = flag === '--write';
if (!packPath) {
  console.error('Usage: node tools/add_locale_keys.js <pack.json> [--write]');
  process.exit(1);
}

const pack = JSON.parse(fs.readFileSync(packPath, 'utf8'));
if (pack.type !== 'strings' || !pack.data || typeof pack.data !== 'object') {
  console.error('Not a strings pack (needs "type": "strings" and "data").');
  process.exit(1);
}

const dir = path.join('assets', 'locales');
let changed = 0;
for (const [lang, strings] of Object.entries(pack.data)) {
  const file = path.join(dir, `${lang}.json`);
  if (!fs.existsSync(file)) {
    console.log(`– ${lang}: no ${file} in the app, skipped (the pack still covers it)`);
    continue;
  }
  const raw = fs.readFileSync(file, 'utf8');
  const obj = JSON.parse(raw);
  const added = [], updated = [];
  for (const [k, v] of Object.entries(strings)) {
    if (typeof v !== 'string') continue;
    if (!(k in obj)) added.push(k);
    else if (obj[k] !== v) updated.push(k);
    else continue;
    obj[k] = v;
  }
  if (!added.length && !updated.length) {
    console.log(`= ${lang}: already up to date`);
    continue;
  }
  changed++;
  console.log(`${write ? '✔' : '•'} ${lang}: +${added.length} new, ${updated.length} updated`);
  if (write) {
    const out = JSON.stringify(obj, null, 2) + (raw.endsWith('\n') ? '\n' : '');
    fs.writeFileSync(file, out, 'utf8');
  }
}
console.log(write
  ? `Done: ${changed} file(s) written.`
  : `Dry run: ${changed} file(s) would change. Add --write to save.`);
