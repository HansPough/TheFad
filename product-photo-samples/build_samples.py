from pathlib import Path
from PIL import Image, ImageOps
root = Path(__file__).parent
raw = root / '.raw'
items = {
'classic-cotton-tee-black': '6046205',
'classic-cotton-tee-white': '37704838',
'oversized-graphic-tee-sage': '34156905',
'oversized-graphic-tee-white': '17385274',
'polo-shirt-maroon': '7362853',
'polo-shirt-navy': '36061621',
'cargo-shorts-black': '3140044',
'cargo-shorts-khaki': '35495273',
'jogger-pants-gray': '4611657',
'slim-fit-jeans-blue': '33516576',
'slim-fit-jeans-black': '8096460',
'floral-midi-dress-floral': '31683079',
'satin-slip-dress-black': '33365179',
'satin-slip-dress-wine': '19486523',
'denim-jacket-blue': '6765178',
'pullover-hoodie-black': '29996214',
'pullover-hoodie-gray': '907863',
'bucket-hat-beige': '7956560',
'bucket-hat-black': '5918878',
'canvas-tote-bag-natural': '35685413',
}
for slug, photo_id in items.items():
    source = raw / f'{photo_id}.jpg'
    if not source.is_file():
        raise SystemExit(f'Missing source photo {photo_id}')
    target = root / f'{slug}.jpg'
    with Image.open(source) as im:
        im = ImageOps.exif_transpose(im).convert('RGB')
        im = ImageOps.fit(im, (640, 800), method=Image.Resampling.LANCZOS, centering=(0.5, 0.5))
        im.save(target, 'JPEG', quality=86, optimize=True, progressive=True)
    with Image.open(target) as check:
        if check.size != (640, 800): raise SystemExit(f'Wrong dimensions: {target}')
    if target.stat().st_size > 3 * 1024 * 1024: raise SystemExit(f'Too large: {target}')
print(f'Created and verified {len(items)} JPEGs (640x800).')
