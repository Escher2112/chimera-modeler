# Printing from Chimera: the plan (research 2026-12-06, nothing built yet)

**The goal:** model in Chimera, then print from Chimera, on a filament (FDM) printer, with no second app. Slicing and
supports are borrowed from the established open-source slicers, not rewritten. What Chimera has today: `--export-print`,
a sealed binary STL in millimetres, Z up, checked edge by edge (PrintExport.swift, tools/check_stl.py).

Everything below was read from the linked sources on 2026-12-06. Items marked UNVERIFIED could not be confirmed. This is
not legal advice.

## 1. Licences: why the slicer must stay a separate program

| Project | Licence |
|---|---|
| OrcaSlicer | AGPL-3.0 ([LICENSE.txt](https://raw.githubusercontent.com/SoftFever/OrcaSlicer/main/LICENSE.txt)) |
| PrusaSlicer (and its core, libslic3r) | AGPL-3.0 ([LICENSE](https://raw.githubusercontent.com/prusa3d/PrusaSlicer/master/LICENSE)) |
| Bambu Studio | AGPL-3.0; its network plugin is non-free ([README](https://github.com/bambulab/BambuStudio)) |
| CuraEngine | AGPL-3.0 ([LICENSE](https://raw.githubusercontent.com/Ultimaker/CuraEngine/main/LICENSE)); the Cura front end is LGPL-3.0 |

Chimera is MIT. The GNU FAQ ([mere aggregation](https://www.gnu.org/licenses/gpl-faq.html#MereAggregation)) treats
separate programs talking through command-line arguments, pipes and files as separate works: running an unmodified slicer
binary keeps Chimera MIT (ship the slicer's licence text and a source offer if it is bundled). Linking or copying slicer
code (libslic3r included) makes one combined work, and all of it would have to be AGPL. **So: run the slicer, never
link or copy it.**

## 2. The engine: OrcaSlicer first

- **A headless command line** ([wiki: cli_mode](https://github.com/OrcaSlicer/OrcaSlicer/wiki/cli_mode)):
  `orca-slicer model.3mf --load-settings "process.json;printer.json" --load-filaments filament.json --arrange 1 --slice 0 --export-3mf output.3mf`.
  Any print, filament or printer key can be overridden as `--key=value`. Load order: machine first, then process.
- **Its output** is a `.gcode.3mf` (a zip with the G-code at `Metadata/plate_1.gcode`), the file Bambu printers take.
  Plain `.gcode` output from the CLI: UNVERIFIED.
- **Supports from the command line** with the same keys as the GUI: `enable_support`, `support_type`
  (`normal(auto)`, `tree(auto)`, ...), `support_style` (including organic and tree variants)
  ([support settings](https://www.orcaslicer.com/wiki/print_settings/support/support_settings_support)).
- **Printer profiles** for Bambu, Creality, Prusa and QIDI in `resources/profiles/<Vendor>/` as JSON with `inherits`.
  Whether the CLI needs them flattened: UNVERIFIED. Their licence (beyond the repo's AGPL): UNVERIFIED.
- **macOS:** universal (Apple Silicon and Intel), signed builds. The command-line binary's path inside the app: UNVERIFIED.
- Pitfalls reported by a third party ([printago](https://printago.io/blog/orca-slicer-cli-reference)): 200-500 MB of temp
  files per job; `printer_model` in the 3MF must match the machine profile; newer 3MFs need `--allow-newer-file`.

Second choice: PrusaSlicer (`--export-gcode`, `.ini` profiles; the natural pick if the printer is a Prusa; it writes
binary `.bgcode` by default, which needs the AGPL libbgcode to read, or can be switched off in the profile). CuraEngine
has the weakest profile coverage for these printers, and its settings files must be flattened by us.

## 3. Getting the file to the printer, on the home network, no cloud

- **Klipper printers (Moonraker):** one documented HTTP call, `POST /server/files/upload` with `print=true`
  ([Moonraker file API](https://moonraker.readthedocs.io/en/latest/external_api/file_manager/)). The easiest door.
- **Prusa (PrusaLink):** `PUT /api/v1/files/{storage}/{path}` with `Print-After-Upload: ?1`
  ([PrusaLink OpenAPI](https://github.com/prusa3d/Prusa-Link-Web/blob/master/spec/openapi.yaml)). Auth details: UNVERIFIED.
- **Bambu Lab:** only in Developer Mode (LAN only, no cloud, no Bambu support): MQTT over TLS on 8883 and FTPS on 990
  with the printer's access code ([OpenBambuAPI](https://github.com/Doridian/OpenBambuAPI)); the print command points at
  the uploaded `.gcode.3mf`. Since January 2025 Bambu's Authorization Control blocks other software unless Developer Mode
  is on. In May 2026 Bambu sent a cease-and-desist to the author of a fork that restored cloud printing
  ([Tom's Hardware](https://www.tomshardware.com/3d-printing/developer-re-enables-3d-printer-features-that-bambu-lab-disabled-firm-promptly-threatens-legal-action-orcaslicer-bambulab-project-now-shuttered));
  the Software Freedom Conservancy called it an AGPL violation
  ([SFC](https://sfconservancy.org/news/2026/may/18/bambu-studio-3d-printer-agpl-violation-response/)); Bambu says it
  concerns cloud access only ([Bambu forum](https://forum.bambulab.com/t/setting-the-record-straight-on-cloud-access-and-community/252164)).
  Per-model Developer Mode support (P2S, X2D, H2D): UNVERIFIED.

## 4. The module, in stages (each shipped and tested before the next)

1. **Print workspace:** the printer's plate, place / rotate / scale, copies. Orientation and hollowing are field maths
   (Chimera's own).
2. **Slice:** write the sealed STL (or a 3MF), call the slicer with the chosen printer, filament and process profiles,
   supports on or off; read back the `.gcode.3mf`.
3. **Preview:** parse the G-code ourselves (moves per layer are simple; MIT viewers exist for reference:
   [gcode-preview](https://www.npmjs.com/package/gcode-preview)) and show the layers over the model.
4. **Send:** to the printer over the home network, by whichever door the printer has (above).
5. **Later, Chimera's own:** supports designed as field shapes, layers sliced straight from the field.

**Before stage 2, a spike** (an hour): confirm the slicer's binary path on macOS, that STL plus flattened profiles gives a
correct `.gcode.3mf`, and how long a slice takes. **How the slicer gets onto the Mac** (bundled vs a first-run download
of the official release vs the user installs it) is the owner's call; a download needs his yes.
