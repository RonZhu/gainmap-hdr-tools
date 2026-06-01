# Gain Map HDR Tools

macOS command line tools for detecting, preserving, compressing, and rebuilding JPEG images that contain HDR gain maps.

The project was extracted from the production workflow behind [ronzhu.com](https://www.ronzhu.com), where iPhone photographs are published as adaptive Gain Map HDR images while keeping a normal SDR fallback for non-HDR displays.

## What This Solves

Modern iPhone and camera workflows can store HDR highlights in a gain map attached to a normal JPEG. Many generic image optimizers accidentally strip or corrupt that gain map, which turns the image back into SDR or makes it render incorrectly in browsers.

This tool focuses on a practical web-publishing workflow:

- scan folders for JPEG/HEIC files that carry ImageIO-readable HDR gain maps
- recompress large JPEGs while preserving the attached gain map
- resize the primary image and gain map together
- rewrite gain-map metadata for better Apple/Chrome compatibility
- rebuild a gain-map JPEG from a primary image plus a separately extracted gain map

## Requirements

- macOS 13 or later
- Xcode Command Line Tools
- Swift Package Manager

The implementation uses Apple ImageIO, CoreGraphics, and CoreImage. Linux and Windows are not supported.

## Install

```bash
git clone https://github.com/RonZhu/gainmap-hdr-tools.git
cd gainmap-hdr-tools
swift build -c release
```

The binary will be available at:

```bash
.build/release/gainmap-hdr
```

## Usage

Scan a folder:

```bash
gainmap-hdr scan ~/Pictures
```

Compress one JPEG while preserving its gain map:

```bash
gainmap-hdr compress input.jpeg output.jpeg --max-edge 3840 --quality 0.82
```

Clean metadata that can break browser display in some exported JPEGs:

```bash
gainmap-hdr compress input.jpeg output.jpeg --clean-metadata
```

Rewrite the HDR gain-map metadata namespace:

```bash
gainmap-hdr fix-metadata input.jpeg output.jpeg
```

Rebuild a JPEG from a primary image and a separate gain-map JPEG:

```bash
gainmap-hdr rebuild primary.jpeg gain-map.jpeg output.jpeg --max-edge 3840
```

## Notes

- The tool is designed for JPEG gain-map publishing workflows, not full HDR video or RAW development.
- `scan` relies on ImageIO auxiliary data detection, so it may not recognize every vendor-specific format.
- No personal photos are included in this repository. Use your own test images or the public demo site for visual reference.

## License

MIT
