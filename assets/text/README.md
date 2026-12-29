# Text Test Fixtures

These compact subsetted test fonts are distributed under the [SIL Open Font License 1.1](OFL.txt). Original authors, versions, license notices, and input/output SHA-256 digests are recorded in [fonts.json](fonts.json). Subsets are renamed under the `MathDrawAudit` family. The bundled Liberation Sans font remains unchanged; see its [license](../../packaging/licenses/LiberationSans.txt). These fixtures do not need to be installed and are not shipped in runtime packages.

| File | Source | Test Coverage |
| --- | --- | --- |
| `Latin.ttf` | [Noto Sans Regular](https://github.com/notofonts/latin-greek-cyrillic) | `ffi`, `ﬃ`, combining diacritics, precomposed `é`, `U+10780` |
| `Faces.ttc` | Same family Regular & Bold | Face 0 and face 1 widths and outlines |
| `Arabic.ttf` | [Noto Sans Arabic](https://github.com/notofonts/arabic) | Unidirectional RTL and contextual shaping |
| `Han.otf` | [Noto Sans CJK](https://github.com/notofonts/noto-cjk), Simplified Chinese face 2 | Static CFF |
| `Variable.ttf` | [Adwaita Sans](https://gitlab.gnome.org/GNOME/adwaita-fonts) | `wght`, `opsz`, and non-default instances |
| `Width.ttf` | JunicodeVF Roman (`public/junicodevf` from TeX Live) | Coupled `wght` and `wdth` axes |

Rebuilt with Arch packages `noto-fonts 1:2026.12.01-1`, `noto-fonts-cjk 20240730-1`, `adwaita-fonts 51.0-2`, and `fontTools 4.69.1`:

```sh
python3 scripts/text_audit/fixtures.py /usr/share/fonts
python3 scripts/text_audit/golden.py
```

[golden.json](golden.json) was generated via C calls to system HarfBuzz 15.2.0. Each row in `items` has six columns: glyph ID, source UTF-8 byte offset, horizontal/vertical advance, and horizontal/vertical offset (last four in font design units; `advance_pt` is horizontal advance at 12 pt). Empty feature strings preserve standard features; empty axis strings use the default instance. Regenerate only when intentionally updating reference fixtures.
