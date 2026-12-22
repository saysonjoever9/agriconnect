from __future__ import annotations

import hashlib
import io
import os

from PIL import Image

from app.services import plant_model as pm
from conftest import API

CONFIDENT_VECTOR_TOMATO_EARLY = [0.001] * 38
CONFIDENT_VECTOR_TOMATO_EARLY[29] = 0.90  # tomato_early_blight
CONFIDENT_VECTOR_TOMATO_EARLY[30] = 0.05
CONFIDENT_VECTOR_TOMATO_EARLY[37] = 0.019

CLOSE_VECTOR = [0.0] * 38
CLOSE_VECTOR[29] = 0.60  # tomato_early_blight (>= confidence threshold)
CLOSE_VECTOR[37] = 0.46  # tomato_healthy (margin 0.14 < 0.15)
CLOSE_VECTOR[30] = 0.01  # tomato_late_blight; total 1.07 stays within probability tolerance

LOW_VECTOR = [0.01] * 38
LOW_VECTOR[28] = 0.12
LOW_VECTOR[30] = 0.11
LOW_VECTOR[37] = 0.10

WRONG_CROP_VECTOR = [0.001] * 38
WRONG_CROP_VECTOR[0] = 0.91  # apple_scab
WRONG_CROP_VECTOR[1] = 0.03


def test_model_artifacts_are_present_and_verified():
    path = pm.model_path()
    assert path.is_file()
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    assert digest == pm.EXPECTED_SHA256
    assert pm.model_is_verified() is True
    assert len(pm.MODEL_CLASSES) == 38
    assert len(pm.MODEL_CROPS) == 14
    assert "Rice" not in pm.MODEL_CROPS


def test_label_map_matches_disease_reference_content():
    from app.services.seed import load_content

    references = load_content("diseases.json")
    ref_keys = {item["key"] for item in references}
    class_keys = {c.key for c in pm.MODEL_CLASSES}
    assert ref_keys == class_keys
    labels = (pm.model_path().parent / pm.MODEL_LABELS_FILENAME).read_text(encoding="utf-8").splitlines()
    assert len([line for line in labels if line.strip()]) == 38


def test_probabilities_from_output_handles_probabilities_and_logits():
    probs = [0.0] * 38
    probs[3] = 0.8
    probs[0] = 0.2
    assert pm.probabilities_from_output(probs) == probs

    logits = [0.0] * 38
    logits[5] = 2.0
    softmaxed = pm.probabilities_from_output(logits)
    assert abs(sum(softmaxed) - 1.0) < 1e-9
    assert max(range(38), key=lambda i: softmaxed[i]) == 5

    try:
        pm.probabilities_from_output([0.1, 0.2])
        raise AssertionError("expected ModelUnavailableError")
    except pm.ModelUnavailableError:
        pass


def test_normalize_crop_aliases_and_rejection():
    assert pm.normalize_crop("tomato") == "Tomato"
    assert pm.normalize_crop("Maize") == "Corn (maize)"
    assert pm.normalize_crop("corn") == "Corn (maize)"
    assert pm.normalize_crop("bell_pepper") == "Bell pepper"
    assert pm.normalize_crop("Rice") is None
    assert pm.normalize_crop(None) is None
    assert pm.normalize_crop("") is None


def _jpeg_bytes(size=(320, 240), color=(70, 140, 80)) -> bytes:
    image = Image.new("RGB", size, color=color)
    for x in range(0, size[0], 10):
        image.putpixel((x, x % size[1]), (200, 180, 40))
    buffer = io.BytesIO()
    image.save(buffer, format="JPEG", quality=88)
    return buffer.getvalue()


def test_predict_threshold_logic_with_stubbed_scores(monkeypatch):
    pm.plant_model._interpreter = None
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(CONFIDENT_VECTOR_TOMATO_EARLY))
    result = pm.plant_model.predict(_jpeg_bytes(), "Tomato")
    assert result["uncertain"] is False
    assert result["disease_key"] == "tomato_early_blight"
    assert result["disease_name"] == "Tomato early blight"
    assert result["crop_selected"] == "Tomato"
    assert result["crop_predicted"] == "Tomato"
    assert result["confidence"] > 0.85
    assert len(result["top3"]) == 3
    assert result["source"] == "cloud"
    assert result["top3"][0]["key"] == "tomato_early_blight"

    # Low confidence -> uncertain, never a forced diagnosis.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(LOW_VECTOR))
    low = pm.plant_model.predict(_jpeg_bytes(), "Tomato")
    assert low["uncertain"] is True
    assert low["disease_key"] == "uncertain"
    assert low["disease_name"] == "Uncertain result"
    assert "not confident" in low["uncertain_reason"].lower()

    # Close top two classes -> uncertain.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(CLOSE_VECTOR))
    close = pm.plant_model.predict(_jpeg_bytes(), "Tomato")
    assert close["uncertain"] is True
    assert "too close" in close["uncertain_reason"].lower()

    # Confident prediction for a different crop than selected -> uncertain.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(WRONG_CROP_VECTOR))
    wrong = pm.plant_model.predict(_jpeg_bytes(), "Tomato")
    assert wrong["uncertain"] is True
    assert wrong["crop_predicted"] == "Apple"
    assert "looks like Apple" in wrong["uncertain_reason"]

    # Unsupported crop is rejected before inference.
    try:
        pm.plant_model.predict(_jpeg_bytes(), "Rice")
        raise AssertionError("expected InvalidCropError")
    except pm.InvalidCropError as exc:
        assert "supported" in str(exc).lower()


def test_model_unavailable_when_file_missing(monkeypatch, tmp_path):
    monkeypatch.setattr(pm, "model_path", lambda: tmp_path / "missing.tflite")
    pm.plant_model._interpreter = None
    try:
        pm.plant_model.predict(_jpeg_bytes(), "Tomato")
        raise AssertionError("expected ModelUnavailableError")
    except pm.ModelUnavailableError as exc:
        assert "not installed" in str(exc).lower()


def test_real_tflite_inference_runs_on_server():
    pm.plant_model._interpreter = None
    # Use a synthetic leaf-like image; we only assert the model executes and
    # returns a well-formed, threshold-checked answer.
    image = Image.new("RGB", (400, 300), (48, 120, 60))
    pixels = image.load()
    for x in range(400):
        for y in range(0, 300, 7):
            pixels[x, y] = (190, 170, 45) if (x + y) % 3 == 0 else (40, 100, 50)
    buffer = io.BytesIO()
    image.save(buffer, format="JPEG", quality=90)
    result = pm.plant_model.predict(buffer.getvalue(), "Tomato")
    assert set(result) >= {
        "crop_selected",
        "crop_predicted",
        "disease_key",
        "disease_name",
        "confidence",
        "uncertain",
        "uncertain_reason",
        "top3",
        "model_version",
        "source",
    }
    assert result["crop_selected"] == "Tomato"
    assert 0.0 <= result["confidence"] <= 1.0
    assert len(result["top3"]) == 3
    assert result["source"] == "cloud"
    if not result["uncertain"]:
        assert result["disease_key"] != "uncertain"
        assert result["crop_predicted"] == "Tomato"
    else:
        assert result["disease_key"] == "uncertain"
        assert result["uncertain_reason"]


def test_upload_detection_image_validation_and_retrieval(client, make_user, sample_image_bytes):
    user = make_user()
    unauth = client.post(f"{API}/uploads/detection-image", files={"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")})
    assert unauth.status_code == 401

    response = client.post(
        f"{API}/uploads/detection-image",
        headers=user["headers"],
        files={"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["url"].startswith("http://testserver/uploads/detections/")
    assert body["bytes"] == len(sample_image_bytes)
    assert body["key"].startswith("detections/")

    served = client.get(f"/uploads/{body['key']}")
    assert served.status_code == 200
    assert served.content == sample_image_bytes

    # PNG is accepted too.
    png_buffer = io.BytesIO()
    Image.new("RGB", (64, 64), (20, 120, 30)).save(png_buffer, format="PNG")
    png_response = client.post(
        f"{API}/uploads/detection-image",
        headers=user["headers"],
        files={"image": ("leaf.png", png_buffer.getvalue(), "image/png")},
    )
    assert png_response.status_code == 200

    # Non-images and tiny images are rejected.
    bad = client.post(
        f"{API}/uploads/detection-image",
        headers=user["headers"],
        files={"image": ("fake.jpg", b"this is not an image at all", "image/jpeg")},
    )
    assert bad.status_code == 422

    small_buffer = io.BytesIO()
    Image.new("RGB", (8, 8), (0, 0, 0)).save(small_buffer, format="JPEG")
    tiny = client.post(
        f"{API}/uploads/detection-image",
        headers=user["headers"],
        files={"image": ("tiny.jpg", small_buffer.getvalue(), "image/jpeg")},
    )
    assert tiny.status_code == 422

    # Blocked file types (e.g. SVG/HTML pretending to be images) are rejected.
    svg = b"<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>"
    blocked = client.post(
        f"{API}/uploads/detection-image",
        headers=user["headers"],
        files={"image": ("x.svg", svg, "image/svg+xml")},
    )
    assert blocked.status_code == 422


def test_cloud_analyze_endpoint(client, make_user, sample_image_bytes, monkeypatch):
    user = make_user()
    files = {"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")}
    assert client.post(f"{API}/detections/analyze", files=files, data={"crop": "Tomato"}).status_code == 401

    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(CONFIDENT_VECTOR_TOMATO_EARLY))
    ok = client.post(
        f"{API}/detections/analyze",
        headers=user["headers"],
        files={"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")},
        data={"crop": "Tomato"},
    )
    assert ok.status_code == 200, ok.text
    body = ok.json()
    assert body["disease_key"] == "tomato_early_blight"
    assert body["uncertain"] is False
    assert body["source"] == "cloud"
    assert body["crop_selected"] == "Tomato"
    assert "thresholds" not in body
    assert len(body["top3"]) == 3

    # Crop mismatch yields an explicit uncertain result rather than a wrong diagnosis.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(WRONG_CROP_VECTOR))
    mismatch = client.post(
        f"{API}/detections/analyze",
        headers=user["headers"],
        files={"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")},
        data={"crop": "Tomato"},
    )
    assert mismatch.status_code == 200
    assert mismatch.json()["uncertain"] is True
    assert mismatch.json()["disease_key"] == "uncertain"

    # Rice is not supported by this model and must be rejected honestly.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", lambda image: list(CONFIDENT_VECTOR_TOMATO_EARLY))
    rice = client.post(
        f"{API}/detections/analyze",
        headers=user["headers"],
        files={"image": ("rice.jpg", sample_image_bytes, "image/jpeg")},
        data={"crop": "Rice"},
    )
    assert rice.status_code == 422
    assert "supported" in rice.json()["detail"].lower()

    # Invalid images are rejected before inference.
    bad = client.post(
        f"{API}/detections/analyze",
        headers=user["headers"],
        files={"image": ("bad.jpg", b"not an image", "image/jpeg")},
        data={"crop": "Tomato"},
    )
    assert bad.status_code == 422

    # Missing model file surfaces as 503, not a fabricated result.
    monkeypatch.setattr(pm.plant_model, "_infer_sync", pm.PlantDiseaseModel._infer_sync.__get__(pm.plant_model))
    pm.plant_model._interpreter = None
    real_path = pm.model_path
    monkeypatch.setattr(pm, "model_path", lambda: real_path().parent / "missing_model.tflite")
    unavailable = client.post(
        f"{API}/detections/analyze",
        headers=user["headers"],
        files={"image": ("leaf.jpg", sample_image_bytes, "image/jpeg")},
        data={"crop": "Tomato"},
    )
    assert unavailable.status_code == 503
    assert "not installed" in unavailable.json()["detail"].lower()


def test_model_manifest_and_download(client, make_user):
    user = make_user()
    assert client.get(f"{API}/models/manifest").status_code == 401
    response = client.get(f"{API}/models/manifest", headers=user["headers"])
    assert response.status_code == 200
    models = response.json()["models"]
    assert len(models) == 1
    info = models[0]
    assert info["id"] == pm.MODEL_ID
    assert info["available"] is True
    assert info["sha256"] == pm.EXPECTED_SHA256
    assert info["classes_count"] == 38
    assert len(info["crops"]) == 14
    assert info["size_bytes"] == os.path.getsize(pm.model_path())
    assert "Rice" not in info["crops"]
    assert info["download_url"].endswith(f"/api/v1/models/{pm.MODEL_ID}/file")

    assert client.get(f"{API}/models/{pm.MODEL_ID}/file").status_code == 401
    download = client.get(f"{API}/models/{pm.MODEL_ID}/file", headers=user["headers"])
    assert download.status_code == 200
    assert hashlib.sha256(download.content).hexdigest() == pm.EXPECTED_SHA256
    assert download.headers["x-model-sha256"] == pm.EXPECTED_SHA256
    assert download.headers["cache-control"].startswith("private")

    missing = client.get(f"{API}/models/unknown-model/file", headers=user["headers"])
    assert missing.status_code == 404
