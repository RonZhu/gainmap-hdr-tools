# Technical Notes

## Gain Map Detection

The `scan` command uses ImageIO auxiliary data:

```swift
CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
```

This catches gain maps that the Apple imaging stack can parse as HDR auxiliary data. It is intentionally stricter than a raw marker search, because the web-publishing workflow needs files that can survive ImageIO read/write cycles.

## Compression Strategy

The `compress` command:

1. Decodes the primary image through ImageIO.
2. Resizes it when the long edge is above `--max-edge`.
3. Re-encodes JPEG at `--quality`.
4. Reads the attached HDR gain map auxiliary data.
5. Resizes the gain map by the same primary-image scale, capped to a practical max edge.
6. Writes the gain map back through `CGImageDestinationAddAuxiliaryDataInfo`.

This avoids the common failure where a generic optimizer keeps the visible JPEG but drops the HDR data.

## Metadata Repair

The `fix-metadata` command writes the Apple HDRGainMap namespace and `HDRGainMapVersion=65536`. This came from a browser compatibility issue where some exported files rendered as SDR or failed HDR detection on desktop Chrome even though the gain-map payload existed.

## Rebuild Flow

The `rebuild` command is for workflows where the primary JPEG and gain map have already been separated. It converts the gain-map JPEG to 8-bit linear grayscale data and attaches it as ImageIO HDR auxiliary data.

## Limitations

- The current implementation targets macOS ImageIO-compatible gain-map images.
- The gain map data path assumes 8-bit grayscale auxiliary data.
- Vendor-specific MPF layouts that ImageIO cannot parse may need a separate extractor before `rebuild`.
