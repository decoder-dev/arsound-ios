"""Regenerate the three AppIcon rasters from the editable SVG using Inkscape 1.4+."""

from pathlib import Path
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET


HERE = Path(__file__).resolve().parent
SOURCE = HERE / 'Crossound.svg'
DEST = HERE.parents[1] / 'Arsound/Resources/Assets.xcassets/AppIcon.appiconset'
SVG = 'http://www.w3.org/2000/svg'
ET.register_namespace('', SVG)
ET.register_namespace('xlink', 'http://www.w3.org/1999/xlink')


def render(work, variant, name, mode, color_type):
    tree = ET.parse(SOURCE)
    art = tree.getroot()
    for stop in art.iter(f'{{{SVG}}}stop'):
        color = stop.get(f'data-{variant}')
        if color:
            stop.set('stop-color', color)
    if variant == 'dark':
        # The Home Screen supplies its own background for dark appearances.
        art.remove(art.find(f"{{{SVG}}}rect[@id='background']"))
    doc = work / f'{variant}.svg'
    tree.write(doc, encoding='utf-8', xml_declaration=True)
    image = work / name
    subprocess.run([
        'inkscape', str(doc), f'--export-filename={image}',
        f'--export-png-color-mode={mode}', '--export-png-use-dithering=false',
        '--export-png-compression=9',
    ], check=True)
    raster = image.read_bytes()
    assert raster[:8] == b'\x89PNG\r\n\x1a\n' and raster[12:16] == b'IHDR'
    assert struct.unpack('>IIBB', raster[16:26]) == (1024, 1024, 8, color_type)
    (DEST / name).write_bytes(raster)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as working:
        tmp = Path(working)
        render(tmp, 'any', 'Crossound.png', 'RGB_8', 2)
        render(tmp, 'dark', 'Crossound-dark.png', 'RGBA_8', 6)
        render(tmp, 'tinted', 'Crossound-tinted.png', 'Gray_8', 0)
