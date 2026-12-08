"""Checked access to the current checkpoint and its saved accuracy evidence.

Historical configuration and arithmetic sources remain immutable. The current
release pointer lives at the project root; this adapter never exports or trains.
Model libraries are imported only when CPU inference is requested.
"""
from pathlib import Path
import csv
import hashlib
import importlib.metadata
import json
import math
import platform

PROJECT = Path(__file__).resolve().parent.parent
RELEASE = PROJECT / "CURRENT_RELEASE.json"
WINNER_SHA = "184c4d04c848df75baa77f5e047fd8bcd8c752aac429f35bec2f0fadc9c115b8"
LEVELS = (0, 25, 50, 60, 75)


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def sha(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def project_path(value):
    path = Path(value)
    if not path.is_absolute():
        path = PROJECT / path
    path = path.resolve()
    require(path.is_relative_to(PROJECT.resolve()), f"Path escapes project: {value}")
    return path


def checked_json(reference):
    path = project_path(reference["path"])
    require(sha(path) == reference["sha256"], f"Saved evidence SHA256 mismatch: {path}")
    return read(path)


def active_config_path():
    release = read(RELEASE)
    require(release["schema"] == "sst2-active-release-v2"
            and release["checkpoint_sha256"] == WINNER_SHA,
            "Current release does not select the audited new winner")
    path = project_path(release["model_config"])
    require(sha(path) == release["model_config_sha256"], "Active checkpoint configuration changed")
    return path


def checked_config(path=None, *, verify_runtime=False):
    config = read(active_config_path() if path is None else project_path(path))
    require(config["schema"] == "bert-base-active-v1"
            and config["checkpoint_sha256"] == WINNER_SHA,
            "Active configuration does not describe the audited new winner")
    require(config["architecture"] == {"T": 64, "layers": 12, "heads": 12,
                                       "hidden_size": 768, "d_head": 64, "jobs": 144},
            "Expected BERT-base T64 architecture")
    training = config["training"]
    require((training["epoch"], training["learning_rate"], training["seed"]) == (1, 3e-6, 42),
            "Expected additional epoch 1, LR3e-6, seed42")
    require(config["pruning"]["levels"] == list(LEVELS)
            and config["pruning"]["percent"] in LEVELS, "Unexpected pruning levels")
    identity_path = project_path(config["export"]["path"]) / "frozen_identity.json"
    require(sha(identity_path) == config["export"]["identity_sha256"], "Frozen export identity changed")
    identity = read(identity_path)
    require(config["checkpoint"] == identity["checkpoint"]
            and config["checkpoint_sha256"] == identity["checkpoint_sha256"]
            and config["checkpoint_files_sha256"] == identity["checkpoint_files_sha256"]
            and config["runtime"] == identity["runtime"], "Active configuration differs from frozen export identity")
    checkpoint = project_path(config["checkpoint"])
    for name, expected in config["checkpoint_files_sha256"].items():
        path = (checkpoint / name).resolve()
        require(path.is_relative_to(checkpoint) and sha(path) == expected,
                f"Checkpoint/tokenizer file changed: {name}")
    data = config["dataset"]
    require((data["samples"], data["train_samples"]) == (identity["validation_samples"], identity["train_samples"])
            == (10000, 58221), "Unexpected custom split sizes")
    for path_key, hash_key, frozen_name in (("path", "sha256", "validation.csv"),
                                          ("train_path", "train_sha256", "train.csv"),
                                          ("manifest_path", "manifest_sha256", "manifest.json")):
        require(data[hash_key] == identity["data_files_sha256"][frozen_name]
                and sha(project_path(data[path_key])) == data[hash_key], f"Pinned dataset file changed: {frozen_name}")
    manifest = read(project_path(data["manifest_path"]))
    require(manifest == identity["original_split_manifest"], "Custom split manifest differs from frozen identity")
    freeze_path = PROJECT / "output/training/fp32_optimization_20261007_031947/candidate_sweep_source_freeze.json"
    require(sha(freeze_path) == identity["source_freeze_sha256"], "Frozen source list changed")
    for name, expected in read(freeze_path).items():
        require(sha(project_path(name)) == expected, f"Frozen arithmetic/evaluation source changed: {name}")
    for name, key in (("export_new_checkpoint.py", "exporter_source_sha256"),
                      ("new_checkpoint_memory_layout.py", "layout_helper_source_sha256")):
        require(sha(PROJECT / "workload_v2_base" / name) == identity[key], f"Frozen export source changed: {name}")
    checked_json(config["accuracy_evidence"])
    checked_json(config["fp32_evidence"])
    if verify_runtime:
        require(runtime() == config["runtime"], "Use the pinned .venv CPU runtime; runtime differs from export")
    return config


def runtime():
    from transformers.models.bert import modeling_bert
    return dict(python=platform.python_version(), packages={name: importlib.metadata.version(name)
                for name in ("torch", "numpy", "transformers", "tokenizers", "safetensors", "pyarrow")},
                modeling_bert_sha256=sha(modeling_bert.__file__), device="cpu", batch_size=1,
                threads=4, seed=42, deterministic_algorithms=True, attention_implementation="eager",
                model_mode="eval", training=False)


def load_model(config):
    """Load the verified active checkpoint for deterministic CPU inference."""
    import random
    import numpy as np
    import torch
    from transformers import BertForSequenceClassification, BertTokenizerFast
    require(runtime() == config["runtime"], "Use the pinned .venv CPU runtime; runtime differs from export")
    random.seed(42)
    np.random.seed(42)
    torch.manual_seed(42)
    torch.set_num_threads(4)
    torch.use_deterministic_algorithms(True)
    checkpoint = project_path(config["checkpoint"])
    tokenizer = BertTokenizerFast.from_pretrained(checkpoint, local_files_only=True)
    tokenizer.padding_side = tokenizer.truncation_side = "right"
    model, loading = BertForSequenceClassification.from_pretrained(
        checkpoint, local_files_only=True, use_safetensors=True,
        attn_implementation="eager", output_loading_info=True)
    require(not any(loading.get(key) for key in
                    ("missing_keys", "unexpected_keys", "mismatched_keys", "error_msgs")),
            "Active checkpoint failed complete-model loading validation")
    require((model.config.num_hidden_layers, model.config.num_attention_heads,
             model.config.hidden_size, model.config.num_labels) == (12, 12, 768, 2),
            "Expected BERT-base SST-2 architecture")
    return tokenizer, model.cpu().eval()


def load_validation(config):
    path = project_path(config["dataset"]["path"])
    require(sha(path) == config["dataset"]["sha256"], "Custom validation changed")
    with path.open(encoding="utf-8-sig", newline="") as stream:
        rows = list(csv.DictReader(stream))
    require(len(rows) == config["dataset"]["samples"], "Unexpected validation row count")
    for row in rows:
        row["label"], row["source_row"] = int(row["label"]), int(row["source_row"])
        require(row["label"] in (0, 1), "Invalid validation label")
    return rows


def _check_identity(identity, config):
    require(identity["checkpoint_sha256"] == config["checkpoint_sha256"]
            and identity["checkpoint_files_sha256"] == config["checkpoint_files_sha256"]
            and identity["validation_sha256"] == config["dataset"]["sha256"]
            and identity["split_manifest_sha256"] == config["dataset"]["manifest_sha256"]
            and identity["T"] == 64 and identity["total_samples"] == 10000
            and identity["full_validation"] is True and identity["training"] is False,
            "Saved accuracy belongs to a different checkpoint/dataset/inference scope")


def _check_predictions(config, measurement, identity, rows, directory):
    _check_identity(identity, config)
    path = project_path(measurement["prediction_file"])
    require(path.is_relative_to(directory.resolve()), "Prediction file escapes evidence directory")
    require(sha(path) == measurement["prediction_file_sha256"], "Saved prediction SHA256 mismatch")
    saved = read(path)
    require(saved["identity"] == identity and saved["status"] == "COMPLETE",
            "Summary and saved prediction identity/status differ")
    predictions = saved["predictions"]
    require(len(predictions) == saved["total_samples"] == measurement["total_samples"] == len(rows),
            "Saved prediction count differs from complete validation")
    for index, (prediction, row) in enumerate(zip(predictions, rows)):
        require((prediction["sample_index"], prediction["source_split"], prediction["source_row"], prediction["label"])
                == (index, row["source_split"], row["source_row"], row["label"])
                and type(prediction["prediction"]) is int and prediction["prediction"] in (0, 1),
                f"Saved prediction order/source/label differs at row {index}")
    correct = sum(item["prediction"] == item["label"] for item in predictions)
    require(correct == saved["correct"] == measurement["correct"]
            and saved["wrong"] == measurement["wrong"] == len(rows) - correct,
            "Saved accuracy correct/wrong count mismatch")
    for item in (saved, measurement):
        require(math.isclose(item["accuracy"], correct / len(rows), rel_tol=0, abs_tol=1e-12)
                and math.isclose(item["accuracy_percent"], 100 * correct / len(rows), rel_tol=0, abs_tol=1e-10),
                "Saved accuracy percentage mismatch")
    return saved


def verified_measurements(config):
    """Recount all six saved results, including their source IDs and CSV labels."""
    rows = load_validation(config)
    fp32 = checked_json(config["fp32_evidence"])
    sweep = checked_json(config["accuracy_evidence"])
    require(fp32["status"] == sweep["status"] == "COMPLETE"
            and fp32["mode"] == "fp32" and fp32["quantization"] is False
            and sweep["pruning_levels"] == list(LEVELS), "Full saved accuracy evidence is incomplete")
    _check_identity(sweep["identity"], config)
    require(sweep["winner"]["checkpoint_sha256"] == config["checkpoint_sha256"], "Saved sweep winner differs")
    baseline = sweep["baseline_reference"]["fp32"]
    require(baseline["report_sha256"] == config["fp32_evidence"]["sha256"]
            and baseline["prediction_file_sha256"] == fp32["prediction_file_sha256"], "FP32 sweep reference differs")
    saved = _check_predictions(config, fp32, fp32["identity"], rows,
                               project_path(config["fp32_evidence"]["path"]).parent)
    require(saved["mode"] == "fp32" and saved["quantization"] is False, "Saved FP32 inference flags differ")
    result = [{"name": "FP32 CPU", "target": "fp32", **fp32}]
    measurements = {row["prune_v_percent"]: row for row in sweep["measurements"]}
    require(len(measurements) == len(sweep["measurements"]) == len(LEVELS)
            and set(measurements) == set(LEVELS), "Missing or duplicate saved pruning targets")
    for level in LEVELS:
        measurement = measurements[level]
        identity = {**sweep["identity"], "prune_v_percent": level}
        saved = _check_predictions(config, measurement, identity, rows,
                                   project_path(config["accuracy_evidence"]["path"]).parent)
        require(saved["mode"] == "int8_av" and saved["quantization"] is True
                and saved["prune_v_percent"] == level and saved["stats"]["op_count"] == 144 * len(rows),
                "Saved INT8 Attention x V inference flags/job count differ")
        result.append({"name": f"INT8 AV, V{level:02d}", "target": f"int8_v{level:02d}", **measurement})
    return result
