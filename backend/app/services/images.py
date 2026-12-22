from __future__ import annotations

import io

from PIL import Image, ImageOps, UnidentifiedImageError

ALLOWED_IMAGE_FORMATS = {"JPEG", "PNG", "WEBP"}
MAX_IMAGE_PIXELS = 40_000_000


class InvalidImageError(ValueError):
    pass


def validate_image_bytes(data: bytes, max_bytes: int) -> tuple[int, int, str]:
    """Reject non-images, oversized payloads, and decompression bombs."""
    if not data:
        raise InvalidImageError("The image is empty")
    if len(data) > max_bytes:
        raise InvalidImageError("The image is too large")
    Image.MAX_IMAGE_PIXELS = MAX_IMAGE_PIXELS
    try:
        with Image.open(io.BytesIO(data)) as probe:
            probe.verify()
        with Image.open(io.BytesIO(data)) as reopened:
            fmt = (reopened.format or "").upper()
            if fmt not in ALLOWED_IMAGE_FORMATS:
                raise InvalidImageError("Only JPEG, PNG, and WebP images are supported")
            reopened.load()
            width, height = reopened.size
    except InvalidImageError:
        raise
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, ValueError) as exc:
        raise InvalidImageError("The file is not a valid image") from exc
    if width < 32 or height < 32:
        raise InvalidImageError("The image is too small")
    if width * height > MAX_IMAGE_PIXELS:
        raise InvalidImageError("The image dimensions are too large")
    return width, height, fmt


def open_rgb_image(data: bytes) -> Image.Image:
    """Open client images, respecting EXIF orientation and converting to RGB."""
    Image.MAX_IMAGE_PIXELS = MAX_IMAGE_PIXELS
    image = Image.open(io.BytesIO(data))
    image = ImageOps.exif_transpose(image)
    if image.mode != "RGB":
        background = Image.new("RGB", image.size, (255, 255, 255))
        if image.mode in ("RGBA", "LA") or "transparency" in image.info:
            background.paste(image.convert("RGBA"), mask=image.convert("RGBA").split()[-1])
        else:
            background.paste(image.convert("RGB"))
        image = background
    return image
