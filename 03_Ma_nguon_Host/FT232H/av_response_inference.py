"""Feed actual FT232H INT32 AV responses back into one BERT T64 sentence.

This adapter neither calculates an AV Golden nor opens a USB device. ``exchange``
receives one head's preprocessing record and must return an actual, already
validated INT32 C matrix. Context is reconstructed exclusively from that matrix.
The unchanged ``base_model`` remains the authority for pruning and quantization.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
import sys
from typing import Callable

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[3]
if str(ROOT / "workload_v2_base") not in sys.path:
    sys.path.insert(0, str(ROOT / "workload_v2_base"))

import base_model
from active_model import LEVELS


def _digest(value: np.ndarray, dtype: str) -> str:
    return hashlib.sha256(np.asarray(value, dtype=dtype).tobytes(order="C")).hexdigest()


def _readonly(value: np.ndarray) -> np.ndarray:
    result = value.view()
    result.flags.writeable = False
    return result


class AVResponseQuantizer:
    """Replace all 144 AV contexts with C supplied by ``exchange(job_dict)``.

    Job keys match the original observation callback, excluding its software
    ``c``: layer/head/batch_index/op, p/v, a/b, sa/sb, pruned/indices. Layer and
    head are zero based; op is 1..144. Arrays are read-only immediate-use views.
    Exchange must return an ndarray with shape (64,64) and native int32 dtype.
    It owns transport, CRC, JobID, policy, Golden and metadata verification.

    ``on_layer``, if supplied, receives a dictionary after twelve returned C
    matrices form the attention context, before projection/FFN. Its keys are
    layer, operations, context, injected_C_sha256 and restored_context_sha256.
    Whole BertLayer dependency hooks belong to the calling host runner.
    """

    def __init__(self, model, exchange: Callable[[dict], np.ndarray],
                 prune_percent: int = 60, on_layer: Callable[[dict], None] | None = None):
        if type(prune_percent) is not int or prune_percent not in LEVELS:
            raise ValueError(f"prune_percent must be in {LEVELS}")
        if model.training:
            raise ValueError("AVResponseQuantizer requires model.eval()")
        if not callable(exchange) or (on_layer is not None and not callable(on_layer)):
            raise TypeError("exchange and optional on_layer must be callable")
        self.model = model
        self.exchange = exchange
        self.prune_percent = prune_percent
        self.on_layer = on_layer
        self.handles = []
        self.values = {}
        self.records = []
        self.layer_records = []
        self.stats = self._new_stats()

    @staticmethod
    def _new_stats():
        return {"op_count": 0, "C_words": 0, "layers": 0,
                "software_C_used": False, "injected_C_sha256": []}

    def _preprocess(self, p, v):
        # The immutable historical config excludes V60. The current profile
        # already uses this temporary override in demo_predict.py. Keep its
        # duration to one pure preprocessing call and restore even on failure.
        original_levels = base_model.PRUNING_LEVELS
        try:
            base_model.PRUNING_LEVELS = tuple(LEVELS)
            return base_model.preprocess(p, v, self.prune_percent)
        finally:
            base_model.PRUNING_LEVELS = original_levels

    def capture(self, layer):
        def hook(module, args, output):
            if not isinstance(output, torch.Tensor) or tuple(output.shape) != (1, 64, 768):
                raise ValueError("FT232H sentence V projection requires [1,64,768]")
            if output.device.type != "cpu" or output.dtype != torch.float32:
                raise ValueError("FT232H sentence V projection requires CPU FP32")
            if layer in self.values:
                raise ValueError("V projection captured twice before attention context")
            self.values[layer] = output.reshape(1, 64, 12, 64).permute(0, 2, 1, 3)
        return hook

    def replace(self, layer):
        def hook(module, args, output):
            if not isinstance(output, tuple) or len(output) < 2:
                raise ValueError("Call model(..., output_attentions=True) for FT232H contexts")
            context, attention = output[:2]
            if not isinstance(context, torch.Tensor) or tuple(context.shape) != (1, 64, 768):
                raise ValueError("FT232H attention context requires [1,64,768]")
            if not isinstance(attention, torch.Tensor) or tuple(attention.shape) != (1, 12, 64, 64):
                raise ValueError("FT232H attention probabilities require [1,12,64,64]")
            if context.device.type != "cpu" or attention.device.type != "cpu" or \
                    context.dtype != torch.float32 or attention.dtype != torch.float32:
                raise ValueError("FT232H attention context/probabilities require CPU FP32")
            if layer != self.stats["layers"] or layer not in self.values:
                raise ValueError("FT232H attention layers must run once in order 0..11")
            p = attention.detach().numpy()
            v = self.values.pop(layer).detach().numpy()
            a, b, sa, sb, pruned, chosen = self._preprocess(p, v)
            returned_c = np.empty((1, 12, 64, 64), dtype=np.int32)
            operations = []
            for head in range(12):
                operation = layer * 12 + head + 1
                if operation != self.stats["op_count"] + 1:
                    raise ValueError("FT232H head operations must run once in order 1..144")
                job = {"layer": layer, "head": head, "batch_index": 0, "op": operation,
                       "p": _readonly(p[0, head]), "v": _readonly(v[0, head]),
                       "a": _readonly(a[0, head]), "b": _readonly(b[0, head]),
                       "sa": np.float32(sa[0, head, 0, 0]),
                       "sb": np.float32(sb[0, head, 0, 0]),
                       "pruned": _readonly(pruned[0, head]),
                       "indices": _readonly(chosen[0, head])}
                result = self.exchange(job)
                if not isinstance(result, np.ndarray) or result.shape != (64, 64):
                    raise ValueError("exchange must return an ndarray C with shape (64,64)")
                if result.dtype != np.dtype(np.int32):
                    raise ValueError("exchange must return C with native signed int32 dtype")
                # Copy immediately: a transport may reuse its receive buffer.
                returned_c[0, head] = result
                c_hash = _digest(returned_c[0, head], "<i4")
                record = {"layer": layer, "head": head, "batch_index": 0, "op": operation,
                          "P_sha256": _digest(job["p"], "<f4"),
                          "V_fp32_sha256": _digest(job["v"], "<f4"),
                          "A_sha256": _digest(job["a"], "i1"),
                          "V_int8_sha256": _digest(job["b"], "i1"),
                          "scale_A_fp32_hex": f"{int(job['sa'].view(np.uint32)):08x}",
                          "scale_B_fp32_hex": f"{int(job['sb'].view(np.uint32)):08x}",
                          "injected_C_sha256": c_hash}
                self.records.append(record)
                operations.append(operation)
                self.stats["op_count"] += 1
                self.stats["C_words"] += 4096
                self.stats["injected_C_sha256"].append(c_hash)
            # Preserve the original two distinct FP32 multiplies and layout.
            restored = ((returned_c.astype(np.float32) * sa) * sb).astype(np.float32)
            out = torch.from_numpy(restored).permute(0, 2, 1, 3).contiguous().reshape(context.shape)
            event = {"layer": layer, "operations": operations,
                     "injected_C_sha256": _digest(returned_c, "<i4"),
                     "restored_context_sha256": _digest(out.numpy(), "<f4")}
            self.layer_records.append(event)
            self.stats["layers"] += 1
            if self.on_layer is not None:
                self.on_layer({**event, "context": out})
            return (out,) + output[1:]
        return hook

    def __enter__(self):
        if self.handles:
            raise RuntimeError("AVResponseQuantizer is already active")
        if self.model.training:
            raise ValueError("AVResponseQuantizer requires model.eval()")
        layers = self.model.bert.encoder.layer
        if len(layers) != 12:
            raise ValueError("FT232H sentence requires exactly twelve BERT layers")
        self.values.clear()
        self.records.clear()
        self.layer_records.clear()
        self.stats = self._new_stats()
        try:
            for layer_id, layer in enumerate(layers):
                self.handles.append(layer.attention.self.value.register_forward_hook(self.capture(layer_id)))
                self.handles.append(layer.attention.self.register_forward_hook(self.replace(layer_id)))
        except BaseException:
            self.__exit__(*sys.exc_info())
            raise
        return self

    def __exit__(self, *exc):
        for handle in self.handles:
            handle.remove()
        self.handles.clear()
        self.values.clear()
