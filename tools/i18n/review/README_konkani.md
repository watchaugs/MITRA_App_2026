# Konkani (kok) review

Bhashini does not translate into Konkani, so `translate_missing.js` skips it.
`konkani_review.csv` holds **drafts by Claude (AI), not yet reviewed**:
613 strings in Goan Konkani, Devanagari script. Nothing has been written into
`assets/locales/kok.json` yet.

1. A Konkani speaker opens `konkani_review.csv` in Excel or Google Sheets and
   corrects the `kok` column. Keep `{placeholders}` exactly as they are, and keep
   MITRA, AR, OTP and XP in Latin letters. Leave a cell empty to keep English.
2. Save the sheet as CSV (UTF-8).
3. From the app repo root:

```
node tools/i18n/import_review.js tools/i18n/review/konkani_review.csv
node tools/i18n/apply_hand_fixes.js
```

`import_review.js` locks every value in `hand_fixes.json`, so machine
translation never overwrites it. `apply_hand_fixes.js` then writes the values
into `kok.json`.
