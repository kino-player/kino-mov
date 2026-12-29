# kino-mov

Pure-Crystal QuickTime (`.mov`) container demuxer and muxer built on top of `kino-mp4`.

## Features

- **QuickTime `.mov` detection**: `Kino::MOV.detect?(bytes)` distinguishes QuickTime (`qt  ` / `wide` / classic `.mov`) containers from ISO BMFF MP4.
- **Demuxer (`Kino::MOV::Reader`)**:
  - Wraps `Kino::MP4::Reader` with QuickTime-specific conveniences.
  - Parses QuickTime metadata from `moov`/`udta` (`©nam`, `©ART`, `©day`, etc.), iTunes `udta`/`meta`/`ilst`, and QuickTime `moov`/`meta`/`keys`+`ilst`.
  - Exposes `video_tracks`, `audio_tracks`, `subtitle_tracks`, and `timecode_tracks` alongside `read_sample`, `read_next_sample`, `each_sample`, and `seek`.
  - Decodes `tx3g` / QuickTime `text` subtitle sample payloads via `Kino::MOV.decode_text_sample(bytes)`.
- **Muxer (`Kino::MOV::Writer`)**:
  - Writes valid QuickTime `.mov` files with `ftyp` (`qt  `), `wide` + `mdat`, and `moov`.
  - Supports H.264 (`avc1`) video, AAC (`mp4a`), ALAC (`alac`), PCM (`sowt`, `twos`, `fl32`) audio, and `tx3g` subtitle tracks, plus optional QuickTime `udta` metadata.
