#!/usr/bin/env node
'use strict';
// ─────────────────────────────────────────────────────────────────────────────
// Consent text (assets/locales/consent_<lang>.json): machine translation for a
// HUMAN CHECK before it ships. Consent is legal wording under the DPDP Act, so
// nothing is written into a consent file until a person has checked it.
//
// Step 1. Translate the consent lines that are still in English, into a sheet:
//     $env:BHASHINI_USER_ID = "<from dashboard .env>"
//     $env:BHASHINI_API_KEY = "<from dashboard .env>"
//     node tools/i18n/translate_consent.js mni sat
//     → tools/i18n/review/consent_review.csv  (key, English, one column per language)
//     node tools/i18n/translate_consent.js mni sat --dry-run   # count only, no API calls
//
// Step 2. A native speaker (and, for the legal lines, counsel) corrects the
//     cells in Excel / Google Sheets and saves the sheet as CSV (UTF-8).
//
// Step 3. Write the checked lines into the consent files:
//     node tools/i18n/translate_consent.js --apply tools/i18n/review/consent_review.csv
//
// Same safety rules as translate_missing.js: {placeholders} and MITRA, DPDPA,
// AR, OTP, XP are protected; a result that loses one, or that has letters
// from another script, is left empty in the sheet and listed at the end.
// ─────────────────────────────────────────────────────────────────────────────
const fs = require('fs');
const path = require('path');
const { foreignLetters } = require('./script_check');

const DIR = path.join(process.cwd(), 'assets', 'locales');
const OUT = path.join(__dirname, 'review', 'consent_review.csv');
const CONFIG_URL = process.env.BHASHINI_CONFIG_URL ||
  'https://meity-auth.ulcacontrib.org/ulca/apis/v0/model/getModelsPipeline';
const PIPELINE_ID = process.env.BHASHINI_PIPELINE_ID || '64392f96daac500b55c543cd';
const PROTECTED_TERMS = ['MITRA', 'DPDPA', 'ARCore', 'AR', 'OTP', 'XP'];
const BATCH = 8;

const args = process.argv.slice(2);
const DRY = args.includes('--dry-run');
const applyAt = args.indexOf('--apply');
const langs = args.filter((a, i) => !a.startsWith('--') && !(applyAt >= 0 && i === applyAt + 1));

const consentPath = l => path.join(DIR, `consent_${l}.json`);
const readConsent = l => JSON.parse(fs.readFileSync(consentPath(l), 'utf8'));
const writeConsent = (l, obj) =>
  fs.writeFileSync(consentPath(l), JSON.stringify(obj, null, 2) + '\n', 'utf8');
const ph = s => (String(s).match(/\{\w+\}/g) || []).sort().join('|');

function mask(text) {
  const tokens = [];
  let s = text.replace(/\{[A-Za-z_][\w]*\}/g, m => `{${tokens.push(m) - 1}}`);
  for (const term of PROTECTED_TERMS) {
    s = s.replace(new RegExp(`\\b${term}\\b`, 'g'), () => `{${tokens.push(term) - 1}}`);
  }
  return [s, tokens];
}
function unmask(text, tokens) {
  const found = (text.match(/\{\d+\}/g) || []).map(t => Number(t.slice(1, -1)));
  const ok = found.length === tokens.length &&
    [...found].sort((a, b) => a - b).every((v, i) => v === i);
  if (!ok) return null;
  return text.replace(/\{(\d+)\}/g, (_, i) => tokens[Number(i)]);
}

async function translateBatch(texts, tgt) {
  const cfgRes = await fetch(CONFIG_URL, {
    method: 'POST',
    headers: { userID: process.env.BHASHINI_USER_ID, ulcaApiKey: process.env.BHASHINI_API_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      pipelineTasks: [{ taskType: 'translation', config: { language: { sourceLanguage: 'en', targetLanguage: tgt } } }],
      pipelineRequestConfig: { pipelineId: PIPELINE_ID },
    }),
  });
  if (!cfgRes.ok) throw new Error(`config ${tgt}: HTTP ${cfgRes.status}`);
  const c = await cfgRes.json();
  const ep = c.pipelineInferenceAPIEndPoint;
  const serviceId = (c.pipelineResponseConfig || []).find(p => p.taskType === 'translation')?.config?.[0]?.serviceId;
  const res = await fetch(ep.callbackUrl, {
    method: 'POST',
    headers: { [ep.inferenceApiKey?.name]: ep.inferenceApiKey?.value, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      pipelineTasks: [{ taskType: 'translation', config: { language: { sourceLanguage: 'en', targetLanguage: tgt }, serviceId } }],
      inputData: { input: texts.map(source => ({ source })) },
    }),
  });
  if (!res.ok) throw new Error(`translate ${tgt}: HTTP ${res.status}`);
  const d = await res.json();
  const out = d?.pipelineResponse?.find(p => p.taskType === 'translation')?.output || [];
  if (out.length !== texts.length) throw new Error(`expected ${texts.length} results, got ${out.length}`);
  return out.map(o => o?.target ?? '');
}

const csvCell = v => /[",\n\r]/.test(v) ? `"${String(v).replace(/"/g, '""')}"` : String(v);
function parseCsv(text) {
  const rows = []; let row = []; let cell = ''; let q = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (q) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++; }
      else if (ch === '"') q = false;
      else cell += ch;
    } else if (ch === '"') q = true;
    else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(cell); rows.push(row); row = []; cell = '';
    } else cell += ch;
  }
  if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
  return rows.filter(r => r.some(x => x !== ''));
}

// ── Step 3: write checked lines into the consent files ──────────────────────
function apply(file) {
  const [header, ...rows] = parseCsv(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  const cols = header.slice(2);
  const en = readConsent('en');
  const packs = Object.fromEntries(cols.map(l => [l, readConsent(l)]));
  let n = 0; const skipped = [];
  for (const r of rows) {
    const key = r[0];
    if (!key || !(key in en) || key.startsWith('_')) continue;
    cols.forEach((l, i) => {
      const v = (r[i + 2] ?? '').trim();
      if (!v || v === packs[l][key]) return;
      if (ph(v) !== ph(en[key]) || foreignLetters(l, v)) { skipped.push(`${l}/${key}`); return; }
      packs[l][key] = v; n++;
    });
  }
  cols.forEach(l => {
    // The tool can't know whether a person checked the sheet, so it never says so.
    packs[l]._review = `Bhashini translation applied from the review sheet on ${new Date().toISOString().slice(0, 10)} — needs a native-speaker check and counsel review`;
    writeConsent(l, packs[l]);
  });
  console.log(`${n} checked line(s) written to ${cols.map(l => `consent_${l}.json`).join(', ')}`);
  if (skipped.length) {
    console.log('Skipped ({placeholders} changed or letters from another script):');
    skipped.forEach(s => console.log('  ' + s));
  }
}

// ── Step 1: translate what is still English into the review sheet ───────────
(async () => {
  if (applyAt >= 0) return apply(args[applyAt + 1] || OUT);
  if (!langs.length) {
    console.error('Name the languages, e.g.: node tools/i18n/translate_consent.js mni sat');
    process.exit(1);
  }
  if (!DRY && !(process.env.BHASHINI_USER_ID && process.env.BHASHINI_API_KEY)) {
    console.error('Set BHASHINI_USER_ID and BHASHINI_API_KEY first (values from the dashboard .env).');
    process.exit(1);
  }
  const en = readConsent('en');
  // Lines with words to translate (not the hidden _fields, not emoji/flag-only).
  const keys = Object.keys(en).filter(k => !k.startsWith('_') && /[A-Za-z]{2,}/.test(en[k]));
  const result = {}; const failed = [];
  for (const l of langs) {
    const pack = readConsent(l);
    const todo = keys.filter(k => !pack[k] || pack[k] === en[k]);
    console.log(`consent_${l}.json: ${todo.length} line(s) still in English`);
    result[l] = {};
    if (DRY) continue;
    for (let i = 0; i < todo.length; i += BATCH) {
      const chunk = todo.slice(i, i + BATCH);
      const masked = chunk.map(k => mask(en[k]));
      const out = await translateBatch(masked.map(m => m[0]), l);
      chunk.forEach((k, j) => {
        const restored = unmask(out[j] || '', masked[j][1]);
        if (restored && restored !== en[k] && !foreignLetters(l, restored)) result[l][k] = restored;
        else failed.push(`${l}/${k}`);
      });
    }
  }
  if (DRY) return console.log('done (dry run)');
  const lines = [['key', 'English', ...langs].map(csvCell).join(',')];
  for (const k of keys) {
    if (!langs.some(l => k in result[l]) && !failed.some(f => f.endsWith('/' + k))) continue;
    lines.push([k, en[k], ...langs.map(l => result[l][k] || '')].map(csvCell).join(','));
  }
  fs.mkdirSync(path.dirname(OUT), { recursive: true });
  fs.writeFileSync(OUT, '\uFEFF' + lines.join('\r\n') + '\r\n', 'utf8');
  console.log(`Review sheet: ${path.relative(process.cwd(), OUT)} (${lines.length - 1} line(s))`);
  if (failed.length) {
    console.log('Left empty in the sheet (fill in by hand):');
    failed.forEach(f => console.log('  ' + f));
  }
  console.log('Nothing was written into the consent files. After the check:');
  console.log('  node tools/i18n/translate_consent.js --apply tools/i18n/review/consent_review.csv');
})().catch(e => { console.error(e.message || e); process.exit(1); });
