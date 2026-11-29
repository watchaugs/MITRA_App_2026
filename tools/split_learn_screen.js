#!/usr/bin/env node
'use strict';
// ─────────────────────────────────────────────────────────────────────────────
// A3 — one-time split of lib/screens/student/learn_screen.dart (2,854 lines)
// into Dart `part` files, moving the code UNCHANGED:
//
//   learn/learn_quiz_data.dart   failures, QuizSummary, language/subject
//                                helpers, QuizRepository, content model, providers
//   learn/learn_ar_catalog.dart  AR catalogue (manifest, cache, demo fallback)
//                                and the quiz feed notifier
//   learn/learn_widgets.dart     the screen's small widgets (header, tiles, badges…)
//
// learn_screen.dart keeps its imports, three `part` lines, and LearnScreen.
// A part file belongs to the same library: it shares the imports and private
// (_underscore) names, so nothing else changes — every file that imports
// learn_screen.dart still sees the same classes and providers.
//
//   node tools/split_learn_screen.js           dry run: shows what would move
//   node tools/split_learn_screen.js --apply   writes the files
//
// Finds each section by its heading, not by line number; stops without writing
// anything if a heading isn't found exactly once or if learn/ already exists.
// Keeps the file's line endings. Delete this script after the split if you like.
// ─────────────────────────────────────────────────────────────────────────────
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..');
const FILE = path.join(ROOT, 'lib', 'screens', 'student', 'learn_screen.dart');
const OUTDIR = path.join(ROOT, 'lib', 'screens', 'student', 'learn');

const raw = fs.readFileSync(FILE, 'utf8');
const EOL = raw.includes('\r\n') ? '\r\n' : '\n';
const lines = raw.split(/\r?\n/);

function findOnce(test, label) {
  const hits = [];
  lines.forEach((l, i) => { if (test(l.trim())) hits.push(i); });
  if (hits.length !== 1) {
    console.error(`"${label}" found ${hits.length} times (expected 1) — nothing written.`);
    process.exit(2);
  }
  return hits[0];
}
const RULE = /^\/\/\s*═+\s*$/;
// Section headings are a ═ rule line, the title line, a ═ rule line.
function sectionStart(title) {
  const i = findOnce((t) => t === title, title);
  if (!RULE.test(lines[i - 1].trim())) { console.error(`No ═ line above "${title}" — nothing written.`); process.exit(2); }
  return i - 1;
}

const sQuiz = sectionStart('// DOMAIN: Failures');
const sAr = sectionStart('// DATA: AR catalog — live + geofenced, with demo fallback');
const sScreen = sectionStart('// SCREEN');
const sWidgets = findOnce((t) => t.startsWith('// ── Dynamic Themed Header'), '// ── Dynamic Themed Header');
const lastImport = lines.reduce((acc, l, i) => (/^import\s/.test(l) ? i : acc), -1);

if (!(lastImport < sQuiz && sQuiz < sAr && sAr < sScreen && sScreen < sWidgets)) {
  console.error('Sections are not in the expected order — nothing written.');
  process.exit(2);
}
if (fs.existsSync(OUTDIR)) {
  console.error('lib/screens/student/learn/ already exists — nothing written (already split?).');
  process.exit(2);
}

const parts = [
  { file: 'learn_quiz_data.dart', from: sQuiz, to: sAr, what: 'Quiz data: failures, QuizSummary, helpers, repository, content model, providers' },
  { file: 'learn_ar_catalog.dart', from: sAr, to: sScreen, what: 'AR catalogue (manifest, cache, demo fallback) and the quiz feed' },
  { file: 'learn_widgets.dart', from: sWidgets, to: lines.length, what: "The Learn screen's smaller widgets" },
];
// A part file may not contain import/export/library/part directives.
for (const p of parts) {
  const bad = lines.slice(p.from, p.to).findIndex((l) => /^(import|export|library|part)\s/.test(l));
  if (bad !== -1) { console.error(`Line ${p.from + bad + 1} is a directive — cannot move — nothing written.`); process.exit(2); }
}

let moved = 0;
for (const p of parts) {
  moved += p.to - p.from;
  console.log(`lines ${String(p.from + 1).padStart(4)}–${String(p.to).padEnd(4)} → learn/${p.file} (${p.to - p.from} lines)`);
}
console.log(`learn_screen.dart keeps ${lines.length - moved + 5} lines (imports, part lines, LearnScreen).`);

if (!process.argv.includes('--apply')) {
  console.log('\nDry run — nothing written. Run again with --apply.');
  process.exit(0);
}

fs.mkdirSync(OUTDIR);
for (const p of parts) {
  const body = lines.slice(p.from, p.to);
  while (body.length && body[body.length - 1].trim() === '') body.pop();
  const head = [
    "part of '../learn_screen.dart';",
    '',
    `// ${p.what}.`,
    '// Moved unchanged from learn_screen.dart (A3); same library, so it shares',
    "// that file's imports and private names.",
    '',
  ];
  fs.writeFileSync(path.join(OUTDIR, p.file), head.concat(body).join(EOL) + EOL);
}
const keep = [
  ...lines.slice(0, lastImport + 1),
  '',
  '// A3: the data and the small widgets of this screen are in part files',
  '// (same library: they share these imports and the private names).',
  "part 'learn/learn_quiz_data.dart';",
  "part 'learn/learn_ar_catalog.dart';",
  "part 'learn/learn_widgets.dart';",
  ...lines.slice(lastImport + 1, sQuiz),
  ...lines.slice(sScreen, sWidgets),
];
while (keep.length && keep[keep.length - 1].trim() === '') keep.pop();
fs.writeFileSync(FILE, keep.join(EOL) + EOL);
console.log('\nWritten: learn/ (3 part files) and the new learn_screen.dart.');