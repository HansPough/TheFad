/**
 * Attach the sample product photos to the seeded products.
 *
 * File names are "<product-name>-<color>" slugs, e.g.
 * classic-cotton-tee-black.jpg -> Classic Cotton Tee / Black.
 *
 * Run after sql/thefad_demo_seed.sql:  npm run seed:photos
 * Optional flags: --replace (refresh existing photos), --dir <folder>.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { initDb, withClient, closeDb } from '../db.js';

const MIME = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp' };
const slug = (value) => String(value ?? '').toLowerCase().trim()
  .replace(/[^a-z0-9]+/g, '-')
  .replace(/^-+|-+$/g, '');

const args = process.argv.slice(2);
const replace = args.includes('--replace');
const dirFlag = args.indexOf('--dir');
const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const photoDir = path.resolve(dirFlag >= 0 ? args[dirFlag + 1] : path.join(scriptDir, '..', 'product-photo-samples'));

function sampleFiles() {
  if (!fs.existsSync(photoDir)) throw new Error(`Photo folder not found: ${photoDir}`);
  return fs.readdirSync(photoDir, { withFileTypes: true })
    .filter((entry) => entry.isFile() && !entry.name.startsWith('.') && MIME[path.extname(entry.name).toLowerCase()])
    .map((entry) => {
      const ext = path.extname(entry.name).toLowerCase();
      return {
        name: entry.name,
        key: slug(entry.name.slice(0, -ext.length)),
        file: path.join(photoDir, entry.name),
        mime: MIME[ext],
      };
    })
    .sort((a, b) => a.name.localeCompare(b.name));
}

const added = [];
const skipped = [];
const unmatchedFiles = [];
const unmatchedProducts = [];

initDb();
await withClient(async (client) => {
  await client.query("SELECT set_config('app.current_user', 'admin', true)");

  const { rows: variants } = await client.query(`
    SELECT product_id, product_name, category_id, color
      FROM thefad.product
     ORDER BY product_id`);

  const groups = new Map();
  for (const row of variants) {
    const key = `${slug(row.product_name)}-${slug(row.color)}`;
    if (!groups.has(key)) {
      groups.set(key, {
        name: row.product_name,
        color: row.color,
        firstId: row.product_id,
        ids: [],
      });
    }
    groups.get(key).ids.push(row.product_id);
  }

  const files = sampleFiles();
  const covered = new Set();

  for (const file of files) {
    const group = groups.get(file.key);
    if (!group) {
      unmatchedFiles.push(file.name);
      continue;
    }
    covered.add(file.key);

    const { rows: photos } = await client.query(`
      SELECT DISTINCT image_id
        FROM thefad.product_photo
       WHERE product_id = ANY($1::int[])
       ORDER BY image_id`, [group.ids]);

    if (photos.length && !replace) {
      skipped.push(`${file.name} (${photos.length} photo${photos.length === 1 ? '' : 's'} already linked)`);
      continue;
    }
    for (const { image_id: imageId } of photos) {
      await client.query('CALL thefad.sp_remove_product_photo($1, $2, TRUE)', [group.firstId, imageId]);
    }

    const data = fs.readFileSync(file.file);
    await client.query(
      'CALL thefad.sp_add_product_photo($1, $2, $3, TRUE, NULL)',
      [group.firstId, file.mime, data],
    );
    added.push(`${file.name} -> ${group.name} / ${group.color}`);
  }

  for (const [key, group] of groups) {
    if (!covered.has(key)) unmatchedProducts.push(`${group.name} / ${group.color}`);
  }
});

const report = (label, items) => {
  console.log(`${label}: ${items.length}`);
  for (const item of items) console.log(`  - ${item}`);
};
console.log(`Photos from ${photoDir}${replace ? ' (replace mode)' : ''}`);
report('Added', added);
if (skipped.length) report('Skipped (already has photos; use --replace)', skipped);
if (unmatchedFiles.length) report('Files with no matching product/color', unmatchedFiles);
if (unmatchedProducts.length) report('Product/color with no sample photo', unmatchedProducts);

await closeDb();
