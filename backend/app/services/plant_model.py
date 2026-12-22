"""On-server copy of the PlantVillage 38-class TFLite model.

The same model file is offered to the mobile app for offline inference. The
model only supports the crops listed in MODEL_CROPS. It does not detect rice,
pests, nutrient deficiencies, or any disease outside its training classes.
"""

from __future__ import annotations

import hashlib
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from PIL import Image

from app.config import settings
from app.services.images import open_rgb_image

MODEL_ID = "plantvillage-38class"
MODEL_NAME = "PlantVillage Leaf Disease Classifier (38 classes)"
MODEL_VERSION = "plantvillage-38class-1.0.0"
MODEL_FILENAME = "plant_disease_model.tflite"
MODEL_LABELS_FILENAME = "labels.txt"
MODEL_LICENSE = "Apache-2.0 (model); see THIRD_PARTY_NOTICES.md"
INPUT_SIZE = 224
CONFIDENCE_THRESHOLD = 0.60
MARGIN_THRESHOLD = 0.15
# Expected SHA-256 of the pinned model artifact. A mismatch disables the model
# instead of silently serving a different file.
EXPECTED_SHA256 = "12993cc3e05489be62470803a026c958d918f076f0ff23e3c045d6b8b52dd46e"
MODEL_SOURCE_URL = (
    "https://github.com/obeshor/Plant-Diseases-Detector/blob/master/"
    "GreenDoctor/app/src/main/assets/plant_disease_model.tflite"
)


@dataclass(frozen=True)
class ModelClass:
    index: int
    key: str
    crop: str
    disease_name: str
    healthy: bool


# Order must match labels.txt / the model's output tensor and the PlantVillage
# label ordering from the upstream project.
MODEL_CLASSES: list[ModelClass] = [
    ModelClass(0, "apple_scab", "Apple", "Apple scab", False),
    ModelClass(1, "apple_black_rot", "Apple", "Apple black rot", False),
    ModelClass(2, "apple_cedar_apple_rust", "Apple", "Apple cedar apple rust", False),
    ModelClass(3, "apple_healthy", "Apple", "No disease detected (apple)", True),
    ModelClass(4, "blueberry_healthy", "Blueberry", "No disease detected (blueberry)", True),
    ModelClass(5, "cherry_powdery_mildew", "Cherry", "Cherry powdery mildew", False),
    ModelClass(6, "cherry_healthy", "Cherry", "No disease detected (cherry)", True),
    ModelClass(7, "corn_cercospora_gray_leaf_spot", "Corn (maize)", "Cercospora leaf spot (gray leaf spot)", False),
    ModelClass(8, "corn_common_rust", "Corn (maize)", "Common rust", False),
    ModelClass(9, "corn_northern_leaf_blight", "Corn (maize)", "Northern leaf blight", False),
    ModelClass(10, "corn_healthy", "Corn (maize)", "No disease detected (corn)", True),
    ModelClass(11, "grape_black_rot", "Grape", "Grape black rot", False),
    ModelClass(12, "grape_esca", "Grape", "Esca (black measles)", False),
    ModelClass(13, "grape_leaf_blight", "Grape", "Grape leaf blight (Isariopsis leaf spot)", False),
    ModelClass(14, "grape_healthy", "Grape", "No disease detected (grape)", True),
    ModelClass(15, "orange_huanglongbing", "Orange", "Citrus greening (huanglongbing)", False),
    ModelClass(16, "peach_bacterial_spot", "Peach", "Peach bacterial spot", False),
    ModelClass(17, "peach_healthy", "Peach", "No disease detected (peach)", True),
    ModelClass(18, "pepper_bell_bacterial_spot", "Bell pepper", "Bacterial spot (bell pepper)", False),
    ModelClass(19, "pepper_bell_healthy", "Bell pepper", "No disease detected (bell pepper)", True),
    ModelClass(20, "potato_early_blight", "Potato", "Potato early blight", False),
    ModelClass(21, "potato_late_blight", "Potato", "Potato late blight", False),
    ModelClass(22, "potato_healthy", "Potato", "No disease detected (potato)", True),
    ModelClass(23, "raspberry_healthy", "Raspberry", "No disease detected (raspberry)", True),
    ModelClass(24, "soybean_healthy", "Soybean", "No disease detected (soybean)", True),
    ModelClass(25, "squash_powdery_mildew", "Squash", "Powdery mildew (squash)", False),
    ModelClass(26, "strawberry_leaf_scorch", "Strawberry", "Strawberry leaf scorch", False),
    ModelClass(27, "strawberry_healthy", "Strawberry", "No disease detected (strawberry)", True),
    ModelClass(28, "tomato_bacterial_spot", "Tomato", "Tomato bacterial spot", False),
    ModelClass(29, "tomato_early_blight", "Tomato", "Tomato early blight", False),
    ModelClass(30, "tomato_late_blight", "Tomato", "Tomato late blight", False),
    ModelClass(31, "tomato_leaf_mold", "Tomato", "Tomato leaf mold", False),
    ModelClass(32, "tomato_septoria_leaf_spot", "Tomato", "Tomato Septoria leaf spot", False),
    ModelClass(33, "tomato_spider_mites", "Tomato", "Two-spotted spider mite damage", False),
    ModelClass(34, "tomato_target_spot", "Tomato", "Tomato target spot", False),
    ModelClass(35, "tomato_yellow_leaf_curl_virus", "Tomato", "Tomato yellow leaf curl virus", False),
    ModelClass(36, "tomato_mosaic_virus", "Tomato", "Tomato mosaic virus", False),
    ModelClass(37, "tomato_healthy", "Tomato", "No disease detected (tomato)", True),
]

MODEL_CROPS: list[str] = list(dict.fromkeys(c.crop for c in MODEL_CLASSES))


class ModelUnavailableError(RuntimeError):
    pass


class InvalidCropError(ValueError):
    pass


def normalize_crop(value: str | None) -> str | None:
    if not value:
        return None
    cleaned = " ".join(value.strip().lower().replace("_", " ").split())
    aliases = {
        "maize": "corn (maize)",
        "corn": "corn (maize)",
        "corn maize": "corn (maize)",
        "pepper": "bell pepper",
        "pepper bell": "bell pepper",
        "bell pepper": "bell pepper",
        "sour cherry": "cherry",
        "cherry including sour": "cherry",
    }
    cleaned = aliases.get(cleaned, cleaned)
    for crop in MODEL_CROPS:
        if crop.lower() == cleaned:
            return crop
    return None


def model_path() -> Path:
    return settings.model_dir / MODEL_FILENAME


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


_file_hash_cache: dict[str, tuple[int, str]] = {}


def model_available() -> bool:
    path = model_path()
    return path.is_file() and path.stat().st_size > 1_000_000


def model_sha256() -> str | None:
    path = model_path()
    if not path.is_file():
        return None
    stat = path.stat()
    cached = _file_hash_cache.get(str(path))
    if cached and cached[0] == stat.st_size:
        return cached[1]
    digest = _sha256_file(path)
    _file_hash_cache[str(path)] = (stat.st_size, digest)
    return digest


def model_is_verified() -> bool:
    digest = model_sha256()
    return bool(model_available() and digest and digest == EXPECTED_SHA256)


def model_info(public_base_url: str) -> dict[str, Any]:
    path = model_path()
    size = path.stat().st_size if path.is_file() else 0
    return {
        "id": MODEL_ID,
        "name": MODEL_NAME,
        "version": MODEL_VERSION,
        "crops": MODEL_CROPS,
        "classes_count": len(MODEL_CLASSES),
        "size_bytes": size,
        "sha256": model_sha256() or "",
        "license": MODEL_LICENSE,
        "download_url": f"{public_base_url.rstrip('/')}/api/v1/models/{MODEL_ID}/file",
        "available": model_is_verified(),
    }


def _softmax(values: list[float]) -> list[float]:
    import numpy as np

    arr = np.asarray(values, dtype=np.float64)
    arr = arr - np.max(arr)
    exp = np.exp(arr)
    return (exp / exp.sum()).tolist()


def probabilities_from_output(raw: list[float]) -> list[float]:
    """Handle both probability outputs and raw logits defensively."""
    if len(raw) != len(MODEL_CLASSES):
        raise ModelUnavailableError("Model output size does not match the label map")
    total = sum(raw)
    looks_like_probabilities = (
        all(-1e-6 <= value <= 1.0 + 1e-6 for value in raw)
        and abs(total - 1.0) <= 0.08
    )
    return [float(max(0.0, value)) for value in raw] if looks_like_probabilities else _softmax(raw)


class PlantDiseaseModel:
    def __init__(self) -> None:
        self._interpreter: Any | None = None
        self._input_index: int | None = None
        self._output_index: int | None = None
        self._lock = threading.Lock()

    def _ensure_loaded(self) -> None:
        if self._interpreter is not None:
            return
        if not model_available():
            raise ModelUnavailableError("The disease model is not installed on the server")
        if not model_is_verified():
            raise ModelUnavailableError("The disease model failed its integrity check")
        try:
            from ai_edge_litert.interpreter import Interpreter
        except ImportError as exc:  # pragma: no cover - dependency issue
            raise ModelUnavailableError("The on-server TFLite runtime is not installed") from exc
        interpreter = Interpreter(model_path=str(model_path()), num_threads=2)
        interpreter.allocate_tensors()
        input_details = interpreter.get_input_details()
        output_details = interpreter.get_output_details()
        if not input_details or not output_details:
            raise ModelUnavailableError("The disease model has an unexpected signature")
        self._interpreter = interpreter
        self._input_index = input_details[0]["index"]
        self._output_index = output_details[0]["index"]

    def _infer_sync(self, image: Image.Image) -> list[float]:
        import numpy as np

        self._ensure_loaded()
        assert self._interpreter is not None
        rgb = image.convert("RGB").resize((INPUT_SIZE, INPUT_SIZE), Image.Resampling.BILINEAR)
        array = np.asarray(rgb, dtype=np.float32) / 255.0
        batch = np.expand_dims(array, axis=0)
        self._interpreter.set_tensor(self._input_index, batch)
        self._interpreter.invoke()
        output = self._interpreter.get_tensor(self._output_index)
        return [float(v) for v in output.reshape(-1).tolist()]

    def predict(self, image_bytes: bytes, crop_selected: str | None = None) -> dict[str, Any]:
        selected = normalize_crop(crop_selected)
        if not selected:
            raise InvalidCropError(
                "Select a crop supported by the model: " + ", ".join(MODEL_CROPS)
            )
        image = open_rgb_image(image_bytes)
        with self._lock:
            raw = self._infer_sync(image)
        probabilities = probabilities_from_output(raw)
        ranked = sorted(
            (
                {
                    "class_index": idx,
                    "key": MODEL_CLASSES[idx].key,
                    "crop": MODEL_CLASSES[idx].crop,
                    "disease_name": MODEL_CLASSES[idx].disease_name,
                    "healthy": MODEL_CLASSES[idx].healthy,
                    "confidence": round(probabilities[idx], 6),
                }
                for idx in range(len(MODEL_CLASSES))
            ),
            key=lambda item: item["confidence"],
            reverse=True,
        )
        top = ranked[0]
        second = ranked[1]
        confidence = float(top["confidence"])
        margin = confidence - float(second["confidence"])

        uncertain_reason: str | None = None
        if confidence < CONFIDENCE_THRESHOLD:
            uncertain_reason = (
                "The model is not confident enough to name a disease "
                f"(confidence {confidence * 100:.0f}%)."
            )
        elif margin < MARGIN_THRESHOLD:
            uncertain_reason = (
                "The top two matches are too close to call "
                f"(margin {margin * 100:.0f}%)."
            )
        elif top["crop"] != selected:
            uncertain_reason = (
                f"The leaf looks like {top['crop']}, not the selected crop {selected}."
            )
        uncertain = uncertain_reason is not None

        return {
            "crop_selected": selected,
            "crop_predicted": top["crop"],
            "disease_key": "uncertain" if uncertain else top["key"],
            "disease_name": "Uncertain result" if uncertain else top["disease_name"],
            "confidence": round(confidence, 4),
            "uncertain": uncertain,
            "uncertain_reason": uncertain_reason,
            "top3": ranked[:3],
            "model_version": MODEL_VERSION,
            "source": "cloud",
            "thresholds": {
                "confidence": CONFIDENCE_THRESHOLD,
                "margin": MARGIN_THRESHOLD,
            },
        }


plant_model = PlantDiseaseModel()
