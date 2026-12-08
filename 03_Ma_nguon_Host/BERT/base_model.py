"""Shared BERT-base inference and the bit-compatible T64 Attention x V path.

Callback protocol: callback(job_dict), one job per sample/layer/head. Keys:
layer/head (zero based), batch_index, op (1..144), p/v (raw FP32), a/b (INT8),
c (INT32), sa/sb (FP32 scales), pruned (FP32 V), indices (pruned flat indices).
Arrays passed to callbacks are valid for immediate use; copy if retaining them.
"""
from pathlib import Path
import hashlib
import json
import os
import random
import sys

os.environ.setdefault("HF_HUB_OFFLINE", "1")
os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

import numpy as np
import pyarrow.parquet as pq
import torch
from transformers import BertForSequenceClassification, BertTokenizerFast

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parent
CONFIG = json.loads((PROJECT / "config/bert_base.json").read_text(encoding="utf-8"))
CHECKPOINT = ROOT / "checkpoint_sst2"
LAYERS, HEADS, HIDDEN, D_HEAD, T, JOBS = 12, 12, 768, 64, 64, 144
PRUNING_LEVELS = tuple(CONFIG["pruning_percentages"])


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(part)
    return digest.hexdigest()


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def load_model(threads=4):
    if threads < 1:
        raise ValueError("threads must be positive")
    random.seed(42)
    np.random.seed(42)
    torch.manual_seed(42)
    torch.set_num_threads(threads)
    torch.use_deterministic_algorithms(True)
    metadata_file = CHECKPOINT / "provenance.json"
    if not metadata_file.exists():
        raise FileNotFoundError("Run workload_v2_base/download_inputs.py first")
    provenance = json.loads(metadata_file.read_text(encoding="utf-8"))
    if sha256(CHECKPOINT / "model.safetensors") != provenance["safetensors_sha256"]:
        raise RuntimeError("Pinned local BERT-base checkpoint SHA256 mismatch")
    if sha256(CHECKPOINT / "vocab.txt") != provenance["vocab_sha256"]:
        raise RuntimeError("Tokenizer vocabulary SHA256 mismatch")
    tokenizer = BertTokenizerFast.from_pretrained(CHECKPOINT, local_files_only=True)
    tokenizer.padding_side = tokenizer.truncation_side = "right"
    model = BertForSequenceClassification.from_pretrained(
        CHECKPOINT, local_files_only=True, attn_implementation="eager").cpu().eval()
    config = model.config
    if (config.num_hidden_layers, config.num_attention_heads, config.hidden_size,
            config.hidden_size // config.num_attention_heads, config.num_labels) != (12, 12, 768, 64, 2):
        raise ValueError("Expected BERT-base encoder: 12 layers, 12 heads, H768, d64, 2 labels")
    return tokenizer, model


def load_validation():
    manifest = json.loads((ROOT / "inputs/manifest.json").read_text(encoding="utf-8"))
    records = [r for r in manifest["files"] if Path(r["path"]).name.startswith("validation-")]
    if len(records) != 1:
        raise ValueError("Expected exactly one frozen SST2 validation parquet")
    path = ROOT / records[0]["path"]
    if sha256(path) != records[0]["sha256"]:
        raise RuntimeError("SST2 validation SHA256 mismatch")
    data = pq.read_table(path).to_pydict()
    if len(data["label"]) != 872 or set(data["label"]) != {0, 1}:
        raise ValueError("Expected the unchanged 872 labeled SST2 validation examples")
    return data


def encode(tokenizer, texts, length=64):
    if length != 64:
        raise ValueError("This unchanged-RTL branch requires T=64. T128 is NOT a 64x64 job; tiling is not implemented.")
    return tokenizer(texts, return_tensors="pt", padding="max_length", truncation=True,
                     max_length=length)


def quantize(x):
    """Separate scalar per sample/head; exactly golden.quantize FP32 arithmetic."""
    x = np.asarray(x, dtype=np.float32)
    if x.shape[-2:] != (64, 64) or not np.isfinite(x).all():
        raise ValueError("Expected finite [...,64,64] FP32 operands")
    maximum = np.max(np.abs(x), axis=(-2, -1), keepdims=True)
    scales = (maximum * np.float32(1 / 127)).astype(np.float32)
    scales[maximum == 0] = np.float32(1)
    q = np.clip(np.rint(x / scales), -127, 127).astype(np.int8)
    return q, scales


def preprocess(p, v, prune_percent=50):
    p, v = np.asarray(p, dtype=np.float32), np.asarray(v, dtype=np.float32)
    if p.shape != v.shape or p.shape[-2:] != (64, 64) or not np.isfinite(v).all():
        raise ValueError("P and V must be finite tensors with matching [...,64,64] shape")
    if prune_percent not in PRUNING_LEVELS:
        raise ValueError(f"prune_percent must be in {PRUNING_LEVELS}")
    count = 4096 * int(prune_percent) // 100
    flat = v.reshape(*v.shape[:-2], 4096)
    chosen = np.argsort(np.abs(flat), axis=-1, kind="stable")[..., :count]
    pruned = flat.copy()
    np.put_along_axis(pruned, chosen, np.float32(0), axis=-1)
    pruned = pruned.reshape(v.shape)
    a, sa = quantize(p)
    b, sb = quantize(pruned)
    return a, b, sa, sb, pruned, chosen.astype("<u4")


class AVQuantizer:
    """Replace each attention context with quantized AV; later layers consume it.

    The host still computes QK, softmax, projections, FFN, layernorm and classifier.
    No FPGA, UART or simulator is invoked by this software model.
    """
    def __init__(self, model, prune_percent=50, callback=None):
        if prune_percent not in PRUNING_LEVELS:
            raise ValueError(f"prune_percent must be in {PRUNING_LEVELS}")
        if model.training:
            raise ValueError("AVQuantizer is evaluation-only; call model.eval()")
        self.model, self.prune_percent, self.callback = model, prune_percent, callback
        self.handles, self.values = [], {}
        self.stats = {"op_count": 0, "elements_A": 0, "elements_B": 0,
                      "nnz_A": 0, "nnz_B": 0, "mac_dense": 0,
                      "mac_spmm": 0, "mac_spgemm": 0,
                      "max_abs_C": 0, "saturation_events": 0}

    def capture(self, layer):
        def hook(module, args, output):
            batch, length, hidden = output.shape
            if (length, hidden) != (T, HIDDEN):
                raise ValueError("Quantized path requires [batch,64,768]")
            self.values[layer] = output.reshape(batch, T, HEADS, D_HEAD).permute(0, 2, 1, 3)
        return hook

    def replace(self, layer):
        def hook(module, args, output):
            if len(output) < 2:
                raise ValueError("Call model(..., output_attentions=True) with AVQuantizer")
            context, attention = output[:2]
            p = attention.detach().cpu().numpy()
            v = self.values.pop(layer).detach().cpu().numpy()
            a, b, sa, sb, pruned, chosen = preprocess(p, v, self.prune_percent)
            # K=64 and signed INT8 bound every prefix by 64*128*128=1,048,576.
            # Thus INT32 matmul equals the per-add saturated RTL MAC for every job.
            if a.shape[-1] * 128 * 128 > np.iinfo(np.int32).max:
                raise OverflowError("INT32 matmul cannot replace saturating MAC at this K")
            c = np.matmul(a.astype(np.int32), b.astype(np.int32)).astype("<i4", copy=False)
            restored = ((c.astype(np.float32) * sa) * sb).astype(np.float32)
            out = torch.from_numpy(restored).permute(0, 2, 1, 3).contiguous().reshape(context.shape)
            self.stats["op_count"] += int(a.shape[0] * a.shape[1])
            self.stats["elements_A"] += int(a.size)
            self.stats["elements_B"] += int(b.size)
            nnza, nnzb = int(np.count_nonzero(a)), int(np.count_nonzero(b))
            self.stats["nnz_A"] += nnza
            self.stats["nnz_B"] += nnzb
            self.stats["mac_dense"] += int(a.shape[0] * a.shape[1] * 64**3)
            self.stats["mac_spmm"] += nnza * 64
            # Sum over k of nnz(A[:,k])*nnz(B[k,:]), exactly counts index matches.
            nz_a_by_k = np.count_nonzero(a, axis=-2).astype(np.int64)
            nz_b_by_k = np.count_nonzero(b, axis=-1).astype(np.int64)
            self.stats["mac_spgemm"] += int(np.sum(nz_a_by_k * nz_b_by_k))
            self.stats["max_abs_C"] = max(self.stats["max_abs_C"], int(np.abs(c).max()))
            if self.callback:
                for sample in range(a.shape[0]):
                    for head in range(HEADS):
                        self.callback({"layer": layer, "head": head, "batch_index": sample,
                                       "op": layer * HEADS + head + 1,
                                       "p": p[sample, head], "v": v[sample, head],
                                       "a": a[sample, head], "b": b[sample, head],
                                       "c": c[sample, head], "sa": np.float32(sa[sample, head, 0, 0]),
                                       "sb": np.float32(sb[sample, head, 0, 0]),
                                       "pruned": pruned[sample, head], "indices": chosen[sample, head]})
            return (out,) + output[1:]
        return hook

    def __enter__(self):
        if self.handles:
            raise RuntimeError("AVQuantizer is already active")
        for layer_id, layer in enumerate(self.model.bert.encoder.layer):
            self.handles.append(layer.attention.self.value.register_forward_hook(self.capture(layer_id)))
            self.handles.append(layer.attention.self.register_forward_hook(self.replace(layer_id)))
        return self

    def __exit__(self, *exc):
        for handle in self.handles:
            handle.remove()
        self.handles.clear()
        self.values.clear()


def provenance():
    import transformers
    manifest = json.loads((ROOT / "inputs/manifest.json").read_text(encoding="utf-8"))
    checkpoint = json.loads((CHECKPOINT / "provenance.json").read_text(encoding="utf-8"))
    return {"checkpoint": checkpoint, "dataset_id": manifest["dataset_id"],
            "dataset_revision": manifest["dataset_revision"],
            "validation_sha256": next(x["sha256"] for x in manifest["files"]
                                      if Path(x["path"]).name.startswith("validation-")),
            "python": sys.version, "torch": torch.__version__, "numpy": np.__version__,
            "transformers": transformers.__version__, "device": "cpu", "sequence_length": 64,
            "quantizer_source_sha256": sha256(Path(__file__)),
            "quantization": "per sample/head/operand FP32 absmax * FP32(1/127), ties-to-even, [-127,127]",
            "pruning": "floor(4096*percent/100) smallest magnitudes of full V; stable row-major ties",
            "zero_handling": "A mask zeros remain; V padding rows are not forcibly zeroed",
            "dequantization": "FP32(FP32(C)*scale_A)*scale_B",
            "accelerator_execution": "software INT32 oracle only; not RTL or FPGA"}
