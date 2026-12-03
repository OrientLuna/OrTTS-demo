"""Offline model import. Trust roots match apple/OwnModelPackage.m."""
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
import hashlib
import json


APP_VERSION = "0.5.1"

PACKAGES = {
    "S15": ("0.6B · 均衡版 S15 (v0.5)", "v0.5.0", "86291b6f370c60c4703280eed3f596d15bad8ee65dc18074093a87759a74124a"),
    "G4": ("0.6B · 极速版 G4 (v0.5)", "v0.5.0", "46d8330a7586be9d9eb11639d51e902e4d222675bf524bf18f7b10f6540f0fd8"),
    "P5": ("0.6B · 高保真版 P5 (v0.5)", "v0.5.0", "75f2b0fd661107836d1b2ef5e80006c4bb4ac8afa2a6c4a6f2964e9467fe8b76"),
    "Q4": ("0.6B · Q4量化（v0.3.1）", "v0.3.1-ptq-q4", "26cf9f79991fa38eb766541ee34a964c4521cb5130fd61034dad3302bebd0017"),
    "FourRound": ("0.6B · 扩池四轮 P3（本地导入）", "20261109-local-not-release", "ebd5deee7981d75a9b927fc2fd0b0df404287a3c737702a09580d40d9c9cdedd"),
    "Q8": ("0.6B · Q8量化（v0.3.1）", "v0.3.1-preview", "2b23c30f658e88ce8b3215e4ea24dacf8898ffca159a7908f61a8942e9e93720"),
    "Legacy": ("0.6B · LFM解码（历史版）", "v0.2.0-preview", "20e24b0bc7fd0e3b58e31dcb409c07102f9e0ddf33f8e70153f69073271b5f7f"),
}
ALT_MANIFEST_SHA256 = {
    "S15": ("1c3c4a9295b5786406204df68eb0c1f1f45e335a5dbd1295aaff9bcb32cfe8a1",),
    "G4": ("461970526d7ec007a9340ffa315049d09be4dcc99e69eca6a8644ab3c083a40a",),
    "P5": ("33b78ebc0b2175288bbad738e9b3e1564ad0a33964d77bb4c34931f5ec2c7072",),
}


def trusted_manifest_sha256s(package):
    return (PACKAGES[package][2], *ALT_MANIFEST_SHA256.get(package, ()))
PACKAGE_MODEL_IDS = {
    "FourRound": "research-four-round-expanded-1235",
}
LOCAL_ONLY_PACKAGES = {"FourRound"}
P3_ONLY_PACKAGES = {"S15", "G4", "Q4", "FourRound"}
P5_ONLY_PACKAGES = {"P5"}
VOICE_NAMES = {"female": "女声1", "female_2": "女声2", "male": "男声1", "male_2": "男声2"}


def available_packages(four_round_enabled=False):
    return {k: v for k, v in PACKAGES.items() if four_round_enabled or k != "FourRound"}


def normalize_p3_schedule(raw):
    if not isinstance(raw, str):
        raise ValueError(f"无效的 predictor.schedule: {raw!r}")
    key = raw.strip().lower().replace("_", "-")
    if key in ("", "auto", "serial", "15round", "15"):
        return "serial"
    if key in ("four-round", "4round", "grouped4", "p3-four-round"):
        return "four_round"
    raise ValueError(f"不支持的 P3 predictor.schedule: {raw}")


def _manifest_schedule(doc):
    runtime = doc.get("runtime")
    if not isinstance(runtime, dict):
        return None
    pred = runtime.get("predictor")
    if isinstance(pred, dict) and isinstance(pred.get("schedule"), str) and pred["schedule"].strip():
        return normalize_p3_schedule(pred["schedule"])
    for key in ("p3_schedule", "predictor_schedule"):
        if isinstance(runtime.get(key), str) and runtime[key].strip():
            return normalize_p3_schedule(runtime[key])
    return None


def extract_predictor_schedule(root, doc):
    schedule = _manifest_schedule(doc)
    model_json = root / "model.json"
    if model_json.is_file() and model_json.stat().st_size <= 2 * 1024 * 1024:
        try:
            model_doc = json.loads(model_json.read_bytes())
        except ValueError as exc:
            raise ValueError("model.json 解析失败") from exc
        if isinstance(model_doc, dict):
            file_schedule = _manifest_schedule(model_doc)
            if file_schedule is not None:
                if schedule is not None and file_schedule != schedule:
                    raise ValueError(f"模型清单与 model.json 的 predictor.schedule 不一致：{schedule} vs {file_schedule}")
                schedule = file_schedule
    if schedule is not None:
        return schedule
    p3_cfg = root / "P3/predictor/config.json"
    if p3_cfg.is_file():
        try:
            cfg = json.loads(p3_cfg.read_bytes())
        except ValueError:
            cfg = None
        if isinstance(cfg, dict):
            if isinstance(cfg.get("predictor_schedule"), str) and cfg["predictor_schedule"].strip():
                return normalize_p3_schedule(cfg["predictor_schedule"])
            if isinstance(cfg.get("p3_four_round"), bool):
                return "four_round" if cfg["p3_four_round"] else "serial"
    return "serial"


class Cancelled(Exception):
    pass


def safe_path(root, name):
    if not isinstance(name, str) or "\\" in name or "\x00" in name:
        raise ValueError("模型清单包含非法路径")
    p = PurePosixPath(name)
    if p.is_absolute() or not p.parts or any(s in ("", ".", "..") for s in name.split("/")):
        raise ValueError(f"模型路径越界：{name}")
    target = root.joinpath(*p.parts).resolve()
    if not target.is_relative_to(root):
        raise ValueError(f"模型路径越界：{name}")
    return target


def sha256_file(path, cancel=None):
    h = hashlib.sha256()
    with path.open("rb") as f:
        while data := f.read(1024 * 1024):
            if cancel is not None and cancel.is_set():
                raise Cancelled("已停止模型校验")
            h.update(data)
    return h.hexdigest()


@dataclass(frozen=True)
class ModelPack:
    root: Path
    package: str
    manifest_sha256: str
    bridge_sha256: str
    voices: tuple
    variants: tuple
    # Detect changes before reusing a verified directory/loaded engine.
    signatures: tuple
    predictor_schedule: str = "serial"

    def unchanged(self):
        try:
            return all(p.resolve().is_relative_to(self.root) and signature(p) == sig
                       for p, sig in self.signatures)
        except OSError:
            return False


def signature(path):
    s = path.stat()
    return (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)


def verify_pack(directory, package, progress=lambda text: None, cancel=None):
    root = Path(directory).expanduser().resolve(strict=True)
    candidates = [root / "DOWNLOAD_MANIFEST.json", root / "download-manifest.json", root / "model.json"]
    manifest = next((p for p in candidates if p.is_file()), None)
    if manifest is None:
        raise ValueError("请选择完整模型目录（需含 DOWNLOAD_MANIFEST.json、download-manifest.json 或 model.json）")
    if not manifest.resolve().is_relative_to(root) or manifest.stat().st_size > 2 * 1024 * 1024:
        raise ValueError("清单路径或大小无效")
    data = manifest.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest not in trusted_manifest_sha256s(package):
        raise ValueError("模型清单 SHA256 不匹配：请选择对应的模型版本，勿混用模型包")
    doc = json.loads(data)
    expected_model_id = PACKAGE_MODEL_IDS.get(package, "OrientLuna/OrTTS-Qwen3-LFM-0.6B")
    if (doc.get("schema") != "ortts-download-manifest-v1" or
            doc.get("revision") != PACKAGES[package][1] or
            doc.get("model_id") != expected_model_id):
        raise ValueError("模型清单身份不匹配")
    files = doc["files"]
    if not isinstance(files, list) or not 1 <= len(files) <= 256:
        raise ValueError("模型清单文件数无效")
    entries, signatures = {}, [(manifest, signature(manifest))]
    for i, entry in enumerate(files):
        if cancel is not None and cancel.is_set():
            raise Cancelled("已停止模型校验")
        name = entry["path"]
        if name in entries:
            raise ValueError(f"清单重复路径：{name}")
        path = safe_path(root, name)
        progress(f"校验模型 {i + 1}/{len(files)}：{name}")
        before = signature(path)
        if before[2] != entry["bytes"]:
            raise ValueError(f"模型文件大小不匹配：{name}")
        if sha256_file(path, cancel) != entry["sha256"] or before != signature(path):
            raise ValueError(f"模型文件 SHA256 不匹配或校验期间发生修改：{name}")
        entries[name] = entry
        signatures.append((root / name, before))
    decoder = doc.get("runtime", {})
    decoder = decoder.get("decoder", {}) if isinstance(decoder, dict) else {}
    bridge = decoder.get("dequant_manifest", "native/bridge/MANIFEST.json")
    if bridge not in entries:
        raise ValueError("清单中缺少受信任的 bridge/dequant 条目")
    voices = tuple(v for v in VOICE_NAMES if f"voices/{v}.f32" in entries)
    if not voices:
        raise ValueError("模型包没有可用音色")
    model_json = root / "model.json"
    if model_json.is_file() and manifest.name != "model.json" and model_json.resolve().is_relative_to(root):
        signatures.append((model_json, signature(model_json)))
    predictor_schedule = extract_predictor_schedule(root, doc)
    variants = ("P5",) if package in P5_ONLY_PACKAGES else ("P3",) if package in P3_ONLY_PACKAGES else ("P3", "P5")
    return ModelPack(root, package, digest, entries[bridge]["sha256"], voices,
                     variants, tuple(signatures), predictor_schedule)
