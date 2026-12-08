"""Primary FT232H host: offline preflight, explicit live smoke or BERT sentence.

This is the active FT232H transport. It does not program the FPGA or EEPROM and
never substitutes archived or Golden C for actual device responses.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import sys
import time
import traceback

from ft232h_transport import ROOT, D2XXDevice, FrameTransport, codec, require

BASE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BASE))
from source_identity import baseline_bindings, reviewed_workspace_bindings, source_selection

MODEL_PATH = ROOT / 'output/verification/v60_three_mode_selector_20261010_01/fit_01/FROZEN_MODEL.json'
MODEL_SHA = '7238c3fb4985beb38bff8d2d841a9a219e8851804879fe4b01d7fd183f2e9e6c'
sys.path.insert(0, str(ROOT / "workload_v2_base"))


def sha(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def save(path, value):
    with Path(path).open("x", encoding="utf-8") as stream:
        json.dump(value, stream, indent=2, ensure_ascii=False)
        stream.write("\n")


def save_bytes(path, value):
    with Path(path).open("xb") as stream:
        stream.write(value)


def features(a, b):
    import numpy as np
    support = a != 0
    return dict(nnz_A=int(support.sum()), nnz_V=int(np.count_nonzero(b)),
                A_groups=int(support.reshape(64, 16, 4).any(axis=2).sum()),
                empty_V_columns=int((~(b != 0).any(axis=0)).sum()),
                A_row_max=int(support.sum(axis=1).max()))


def expected_mode(f):
    # The existing input-feature tree, with no measured timing lookup.
    na, nv, groups, row = (f[k] for k in ("nnz_A", "nnz_V", "A_groups", "A_row_max"))
    if na <= 1739:
        return (1 if groups <= 88 else 2) if nv <= 205 else (1 if groups <= 789 else 0)
    return (1 if row <= 56 else 2) if groups <= 512 else 0


def verify_response(job, policy, response):
    """Comparison-only int64 Golden. Return a new array of actual received C."""
    import numpy as np
    a, b = job["a"], job["b"]
    require(a.shape == b.shape == (64, 64) and a.dtype == b.dtype == np.dtype("int8"),
            "Expected row-major 64x64 signed INT8 A/V")
    f = features(a, b)
    mode = expected_mode(f) if int(policy) == 3 else int(policy)
    m = response.metadata
    require(response.actual_mode == mode, "Frozen input-feature selector/forced mode differs")
    require(all(m[k] == v for k, v in f.items()), "Actual raw-input features differ")
    mac = (64 ** 3 if mode == 0 else f["nnz_A"] * 64 if mode == 1 else
           int(((a != 0).astype(np.int64) @ (b != 0).astype(np.int64)).sum()))
    require(m["mac_count"] == mac, "Actual support MAC count differs")
    require(m["raw_reads"] == 8192 and m["prep_cycles"] == m["format_cycles"] + 1 and
            m["compute_cycles"] == m["prep_cycles"] + m["kernel_cycles"] + m["cpu_control_cycles"],
            "Compute/formatter metadata differs")
    c = np.asarray(response.c_values, dtype=np.int32).reshape(64, 64).copy()
    golden = a.astype(np.int64) @ b.astype(np.int64)
    require(np.array_equal(c.astype(np.int64), golden), "Actual C differs from int64 Golden")
    return c


class SentenceTransport:
    """AUTO-only by default; optional AUTO then SpMM paired comparisons.

    Only validated AUTO C returns from exchange to the frozen BERT hook. Raw
    partial responses and failures remain in their unique evidence namespace.
    """
    def __init__(self, transport, output, *, paired=False, first_job_id=100000,
                 metrics_source="ACTUAL_FT232H_D2XX_RESPONSE",
                 wall_time_scope="HOST_USB_EXCHANGE_INCLUDES_DRIVER_OS_NOT_WIRE_ONLY"):
        require(type(first_job_id) is int and 0 <= first_job_id <= 0xFFFFFFFF - 288,
                "Invalid first job ID")
        require(isinstance(metrics_source, str) and bool(metrics_source.strip()) and
                isinstance(wall_time_scope, str) and bool(wall_time_scope.strip()),
                "Explicit nonempty evidence and timing scopes required")
        self.transport, self.output, self.paired = transport, Path(output), paired
        self.first_job_id, self.rows, self.operations = first_job_id, [], 0
        self.metrics_source, self.wall_time_scope = metrics_source, wall_time_scope
        self.failed = False

    def one(self, job, policy):
        require(not self.failed, "Job validation failed previously; no reuse")
        index = len(self.rows)
        folder = self.output / "frames" / f"job_{index:03d}"
        folder.mkdir(parents=True, exist_ok=False)
        job_id = self.first_job_id + index
        frame = codec.build_request(job_id, int(policy), job["a"].tobytes(order="C"), job["b"].tobytes(order="C"))
        save_bytes(folder / "request.bin", frame)
        try:
            with (folder / "response.bin").open("xb", buffering=0) as capture:
                result = self.transport.exchange(frame, job_id, int(policy), capture=capture.write)
            c = verify_response(job, int(policy), result.response)
            row = dict(job=index, job_id=job_id, op=int(job["op"]), layer=int(job["layer"]),
                       head=int(job["head"]), policy=int(policy), metadata=result.response.metadata,
                       C_words=4096, C_mismatches=0, request_bytes=result.request_bytes,
                       response_bytes=result.response_bytes, request_sha256=sha(folder / "request.bin"),
                       response_sha256=sha(folder / "response.bin"),
                       C_sha256=hashlib.sha256(c.astype("<i4").tobytes()).hexdigest(),
                       host_exchange_wall_seconds=result.host_exchange_wall_seconds,
                       transport_write_calls=result.write_calls, transport_read_calls=result.read_calls,
                       transport_zero_progress_calls=result.zero_progress_calls,
                       metrics_source=self.metrics_source, wall_time_scope=self.wall_time_scope)
            save(folder / "job.json", row)
            self.rows.append(row)
            return c
        except BaseException:
            self.failed = True
            self.transport.failed = True
            save(folder / "FAILED.json", dict(status="FAIL", error=traceback.format_exc(), retry=False,
                                               request_sha256=sha(folder / "request.bin"),
                                               response_sha256=sha(folder / "response.bin") if (folder / "response.bin").exists() else None))
            raise

    def exchange(self, job):
        require(job["op"] == self.operations + 1 and job["layer"] == self.operations // 12 and
                job["head"] == self.operations % 12 and 0 <= self.operations < 144,
                "Expected ordered layer/head operations 1..144")
        auto = self.one(job, codec.Policy.AUTO)
        if self.paired:
            import numpy as np
            spmm = self.one(job, codec.Policy.SPMM)
            require(np.array_equal(auto, spmm), "AUTO/SpMM C parity differs")
        self.operations += 1
        return auto


def source_bindings():
    sources = list((BASE / "host").glob("*.py")) + [Path(codec.__file__),
               BASE / "source_identity.py", BASE / "SOURCE_MANIFEST.json",
               BASE / "host/av_response_inference.py",
               ROOT / "workload_v2_base/active_model.py", ROOT / "workload_v2_base/base_model.py",
               ROOT / "CURRENT_RELEASE.json", ROOT / 'workload_v2_base/active_checkpoint_v60.json', MODEL_PATH]
    require(sha(MODEL_PATH) == MODEL_SHA, 'Frozen selector model changed')
    # Canonical sources and immutable common model inputs are pinned locally.
    # CURRENT_RELEASE is bound at run start, allowing the project entrypoint
    # to change while the winner checkpoint and V60 profile stay unchanged.
    bindings = baseline_bindings()
    bindings.update(reviewed_workspace_bindings())
    # Candidate RTL and constraints become part of live evidence, when present.
    for subdir in ("rtl", "build"):
        sources += [p for p in (BASE / subdir).rglob("*") if p.is_file()]
    bindings.update({str(p.resolve()): sha(p) for p in sources})
    return bindings


def verify_bindings(bindings):
    for path, expected in bindings.items():
        require(sha(path) == expected, f"Source/input changed during run: {path}")


def preflight():
    # No driver load, USB enumeration, checkpoint loading or inference.
    probe = codec.build_request(7, codec.Policy.AUTO, bytes(4096), bytes(4096))
    codec.parse_request_frame(probe, 7, codec.Policy.AUTO)
    return dict(status="PASS_OFFLINE_PROTOCOL_PREFLIGHT_NOT_HARDWARE_PROOF", protocol_version=2,
                request_bytes=codec.REQUEST_FRAME_BYTES, response_bytes=codec.RESPONSE_FRAME_BYTES,
                C_wire_bits=32, auto_sentence_jobs=144, paired_sentence_jobs=288,
                fifo_clock_hz=60000000, core_clock_hz=50000000,
                physical_device_opened=False, physical_fpga_executed=False,
                eeprom_accessed=False, source_sha256=source_bindings(), source_selection=source_selection())


def run_sentence(model, inputs, session, text):
    import torch
    from av_response_inference import AVResponseQuantizer
    layer_links, handles = [], []
    def record(index):
        def hook(module, args, output):
            hidden = output[0] if isinstance(output, tuple) else output
            layer_links.append(dict(layer=index, hidden_sha256=hashlib.sha256(
                hidden.detach().numpy().astype("<f4").tobytes()).hexdigest()))
        return hook
    try:
        for index, layer in enumerate(model.bert.encoder.layer):
            handles.append(layer.register_forward_hook(record(index)))
        started = time.perf_counter()
        with torch.inference_mode(), AVResponseQuantizer(model, session.exchange, prune_percent=60) as hook:
            logits = model(**inputs, output_attentions=True).logits
        elapsed = time.perf_counter() - started
        require(hook.stats["op_count"] == session.operations == 144 and hook.stats["layers"] == len(layer_links) == 12,
                "Full sentence did not complete all 144 AV operations and 12 layers")
        probabilities = logits.softmax(-1)[0].tolist()
        prediction = int(logits.argmax(-1)[0])
        return dict(text=text, prune_percent=60, logits=logits[0].tolist(), probabilities=probabilities,
                    prediction=prediction, classification=("NEGATIVE", "POSITIVE")[prediction],
                    stats=hook.stats, head_records=hook.records, layer_contexts=hook.layer_records,
                    layer_hidden_outputs=layer_links, input_ids=inputs["input_ids"][0].tolist(),
                    attention_mask=inputs["attention_mask"][0].tolist(),
                    host_inference_with_usb_wall_seconds=elapsed,
                    timing_scope="AFTER_MODEL_AND_TOKENIZER_LOAD; ONE_SENTENCE_CPU_PLUS_USB_PLUS_FPGA; NOT_PURE_FPGA_LATENCY",
                    software_C_used=False, actual_AUTO_C_injected=True)
    finally:
        for handle in handles:
            handle.remove()


def live(args):
    import numpy as np
    require(math.isfinite(args.timeout) and args.timeout > 0, "Finite positive job timeout required")
    require(args.command != "smoke" or not args.paired or args.policy == "auto",
            "--paired requires --policy auto")
    output = args.output_dir.resolve()
    require(output.parent == (ROOT / "output/verification").resolve() and output.name.startswith("ft232h_")
            and not output.exists(), "Use a new output/verification/ft232h_* directory; never overwrite/retry")
    require(args.eeprom_245_confirmed, "Confirm the module EEPROM is configured as FT245 first")
    require(args.programmed_sof.is_file() and args.programmed_sof.suffix.lower() == ".sof",
            "--programmed-sof must name the candidate FIFO image already loaded by the user")
    bindings = source_bindings()
    selection = source_selection()
    bindings[str(args.programmed_sof.resolve())] = sha(args.programmed_sof)
    bindings[str(args.dll.resolve())] = sha(args.dll)
    config = model = tokenizer = inputs = None
    if args.command == "sentence":
        import active_model
        from base_model import encode
        require(bool(args.text.strip()), "Nonempty sentence required")
        config = active_model.checked_config(verify_runtime=True)
        require(config["pruning"]["percent"] == 60, "This candidate preserves active V60")
        for name, digest in config["checkpoint_files_sha256"].items():
            bindings[str(active_model.project_path(config["checkpoint"]) / name)] = digest
        tokenizer, model = active_model.load_model(config)
        inputs = encode(tokenizer, [args.text])
    else:
        require((args.a_bin is None) == (args.v_bin is None), "Pass both --a-bin and --v-bin, or neither")
        if args.a_bin:
            for path in (args.a_bin, args.v_bin):
                require(path.stat().st_size == 4096, "Smoke inputs must be exactly 4096 INT8 bytes each")
                bindings[str(path.resolve())] = sha(path)
            a = np.frombuffer(args.a_bin.read_bytes(), dtype=np.int8).reshape(64, 64).copy()
            b = np.frombuffer(args.v_bin.read_bytes(), dtype=np.int8).reshape(64, 64).copy()
        else:
            # Deterministic signed smoke operands. They are not a BERT sentence.
            a = np.eye(64, dtype=np.int8) * np.int8(-3)
            b = ((np.arange(4096).reshape(64, 64) % 17) - 8).astype(np.int8)
    verify_bindings(bindings)
    output.mkdir(parents=False, exist_ok=False)
    save(output / "STARTED.json", dict(scope="LIVE_FT232H_CANDIDATE", command=args.command, serial=args.serial,
         eeprom_245_confirmation="USER_CONFIRMED_NOT_READ_BACK_BY_RUNNER", programmed_sof=str(args.programmed_sof.resolve()),
         programmed_sof_verification="USER_SUPPLIED_IDENTITY_NOT_FPGA_CONFIGURATION_READBACK",
         source_input_sha256=bindings, source_selection=selection,
         paired=args.paired, physical_device_opened=False))
    session, device, trace = None, None, None
    attempted = opened = configured = False
    def record_open():
        nonlocal opened
        opened = True
    try:
        attempted = True
        device = D2XXDevice.open(args.serial, args.dll, eeprom_245_confirmed=True, on_open=record_open)
        configured = True
        with device:
            transport = FrameTransport(device, timeout=args.timeout)
            session = SentenceTransport(transport, output, paired=args.paired)
            if args.command == "sentence":
                trace = run_sentence(model, inputs, session, args.text)
                trace["checkpoint_sha256"] = config["checkpoint_sha256"]
                save(output / "inference_trace.json", trace)
            else:
                job = dict(op=1, layer=0, head=0, a=a, b=b)
                if args.policy == "auto":
                    session.exchange(job)
                else:
                    session.one(job, {"dense": 0, "spmm": 1, "spgemm": 2}[args.policy])
                    session.operations = 1
            require(device.in_waiting == 0, "Unexpected USB RX bytes at end of run")
        verify_bindings(bindings)
        expected_jobs = (144 if args.command == "sentence" else 1) * (2 if args.paired else 1)
        require(len(session.rows) == expected_jobs, "Incomplete job count")
        save(output / "per_job_results.json", session.rows)
        aggregates = {}
        for policy in sorted(set(row["policy"] for row in session.rows)):
            group = [row for row in session.rows if row["policy"] == policy]
            aggregates[str(policy)] = {name: sum(row["metadata"][name] for row in group) for name in
                ("kernel_cycles", "mac_count", "engine_reads", "engine_writes", "compute_cycles", "format_cycles", "cpu_control_cycles")}
            aggregates[str(policy)].update(jobs=len(group), host_exchange_wall_seconds=sum(row["host_exchange_wall_seconds"] for row in group))
            for name in ("transport_write_calls", "transport_read_calls", "transport_zero_progress_calls"):
                aggregates[str(policy)][name] = sum(row[name] for row in group)
        report = dict(status="PASS_LIVE_RESPONSE_VALIDATED_FT232H_CANDIDATE_NOT_INDEPENDENT_AUDIT",
                      scope="ONE_BERT_SENTENCE_V60" if args.command == "sentence" else "ONE_AV_TRANSPORT_SMOKE_NOT_BERT_PROOF",
                      operations=session.operations, jobs=len(session.rows), C_words=4096 * len(session.rows), C_mismatches=0,
                      physical_device_opened=True, actual_device_responses_validated=True, independent_audit_completed=False,
                      device=device.identity, aggregates_by_policy=aggregates,
                      accuracy_dataset_evaluated=False, production_modified=False, training_executed=False,
                      host_timing_is_not_pure_wire_time=True, source_input_sha256=bindings,
                      source_selection=selection,
                      artifacts_sha256={p.relative_to(output).as_posix(): sha(p) for p in output.rglob("*") if p.is_file()})
        save(output / "verification_report.json", report)
        return report
    except BaseException:
        save(output / "FAILED.json", dict(status="FAIL_FT232H_CANDIDATE", device_open_attempted=attempted,
             physical_device_opened=opened, device_configured=configured,
             completed_jobs=len(session.rows) if session else 0, no_retry=True, error=traceback.format_exc()))
        raise


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    commands = result.add_subparsers(dest="command", required=True)
    commands.add_parser("preflight", help="Offline only; no driver/device/model access")
    for command in ("smoke", "sentence"):
        item = commands.add_parser(command, help="LIVE USB operation: explicit device selection required")
        item.add_argument("--serial", required=True)
        item.add_argument("--dll", required=True, type=Path, help="Absolute vendor D2XX DLL path matching Python bitness")
        item.add_argument("--eeprom-245-confirmed", action="store_true", required=True)
        item.add_argument("--programmed-sof", required=True, type=Path, help="Candidate FIFO image already programmed; identity recorded, not read back")
        item.add_argument("--output-dir", type=Path, required=True)
        item.add_argument("--timeout", type=float, default=30.0, help="Common TX/RX deadline per job, seconds")
        item.add_argument("--paired", action="store_true", help="AUTO then forced SpMM on identical A/V; doubles jobs")
        if command == "sentence":
            item.add_argument("--text", required=True)
        else:
            item.add_argument("--a-bin", type=Path)
            item.add_argument("--v-bin", type=Path)
            item.add_argument("--policy", choices=("auto", "dense", "spmm", "spgemm"), default="auto")
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    result = preflight() if args.command == "preflight" else live(args)
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
