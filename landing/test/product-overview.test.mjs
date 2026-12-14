import assert from 'node:assert/strict';
import { readFile, stat } from 'node:fs/promises';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';

const component = await readFile(new URL('../src/components/franchise/ProductOverview.astro', import.meta.url), 'utf8');

for (const [screen, original, widths] of [
  ['desktop', 'desktop-light', [336, 672, 1049]],
  ['mobile-menu', 'mobile-menu', [96, 176, 369]],
]) {
  test(`hero ${screen} preview has smaller WebP variants and retains the full image for enlargement`, async () => {
    const markup = component.match(new RegExp(`<button[^>]*data-enlarge="${screen}"[^>]*>[\\s\\S]*?</button>`))?.[0];
    assert.ok(markup);
    assert.match(markup, /sizes="\(max-width: 760px\)/);
    assert.ok(markup.includes(`data-enlarge-src="/franchise/${original}.webp"`));
    const originalPath = fileURLToPath(new URL(`../public/franchise/${original}.webp`, import.meta.url));
    const fullSize = await stat(originalPath);
    const full = await sharp(originalPath).metadata();
    assert.equal(full.width, widths.at(-1));
    const candidates = markup.match(/srcset="([^"]+)"/)?.[1].split(',').map(value => value.trim());
    assert.deepEqual(candidates, widths.map(width =>
      `/franchise/${original}${width < full.width ? `-${width}` : ''}.webp ${width}w`));

    for (const width of widths.slice(0, -1)) {
      const path = fileURLToPath(new URL(`../public/franchise/${original}-${width}.webp`, import.meta.url));
      const size = await stat(path);
      const image = await sharp(path).metadata();
      assert.equal(image.format, 'webp');
      assert.equal(image.width, width);
      assert.ok(Math.abs(image.height - full.height * width / full.width) < 1);
      assert.ok(size.size < fullSize.size);
    }
  });
}
