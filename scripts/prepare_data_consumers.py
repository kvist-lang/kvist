#!/usr/bin/env python3
"""Prepare temporary, revision-local consumer sources without editing siblings."""
import json, sys
from pathlib import Path
root, out, vev, html = map(Path, sys.argv[1:])
if not html.is_dir():
    raise SystemExit(f'HTML consumer source is missing: {html}')
# The consumer still uses an obsolete empty-struct constructor spelling.
# Normalize only a temporary module copy; rendering logic is unchanged.
html_copy = out / 'html'
html_copy.mkdir()
for path in html.glob('*.kvist'):
    text = path.read_text().replace('(Render-Error [])', '(Render-Error)')
    (html_copy / path.name).write_text(text)
source = (root / 'benchmarks/data_consumers.kvist').read_text()
for token, path in [('__VEV_APP__', vev / 'src/vev_app'), ('__KVIST_HTML__', html_copy)]:
    if not path.is_dir():
        raise SystemExit(f'consumer source is missing: {path}')
    source = source.replace(json.dumps(token), json.dumps(str(path.resolve())))
(out / 'consumers.kvist').write_text(source)
