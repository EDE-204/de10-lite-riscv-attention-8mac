"""Manual FPGA demo with per-sentence V pruning, using the measured window SOF.

The frozen release and GUI v3 stay unchanged. A runtime choice changes only
Host preprocessing. V0 still quantizes AV to INT8; it is not an FP32 path.
Importing this module never opens USB or programs the FPGA.
"""
from pathlib import Path
import sys
import time
import traceback

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
PROOF_BACKEND = HERE.parent / 'four_policy_20261101'
if str(PROOF_BACKEND) not in sys.path:
    sys.path.insert(0, str(PROOF_BACKEND))
import manual_backend_v2 as proof

b = proof.b
ph = b.ph
rt = b.rt
LEVELS = (0, 25, 50, 60, 75)


def checked_level(value):
    if type(value) is not int or value not in LEVELS:
        raise ValueError('Chọn mức cắt tỉa V0, V25, V50, V60 hoặc V75')
    return value


class ProfileProfiler(ph.Profiler):
    def __init__(self, prune_percent):
        super().__init__()
        self.prune_percent = checked_level(prune_percent)

    def span(self, name):
        # Keep the frozen runner unchanged while labelling the measured scope
        # with the actual level, rather than calling every profile V60.
        if name == 'AV_preprocess_V60_INT8':
            name = f'AV_preprocess_V{self.prune_percent}_INT8'
        return super().span(name)


class _ProfileProgress:
    def __init__(self, *args, prune_percent, onprogress=None, **kwargs):
        self.prune_percent = checked_level(prune_percent)
        self.onprogress = onprogress
        super().__init__(*args, **kwargs)

    def _receive(self):
        c = super()._receive()
        self.rows[-1]['prune_percent'] = self.prune_percent
        if self.onprogress and len(self.rows) % 12 == 0:
            self.onprogress(dict(stage='running', jobs_completed=len(self.rows), jobs_total=144,
                message=f'V{self.prune_percent}: đã nhận {len(self.rows)}/144 AV hợp lệ'))
        return c


class FastProfileSession(_ProfileProgress, b.QueuedSession):
    pass


class FullProfileSession(_ProfileProgress, b.FullQueuedSession):
    pass


def run_profile_sentence(model, tokenizer, text, session, profiler, *, prune_percent):
    """Use the caller's exchange for C; never calculate a fallback C here."""
    level = checked_level(prune_percent)
    from base_model import encode
    start = time.perf_counter()
    with profiler.span('tokenize'):
        inputs = encode(tokenizer, [text])
    with profiler.span('CPU_BERT_other_including_hook_management'):
        with torch.inference_mode(), ph.TrueAVOffloadQuantizer(
                model, session.exchange, prune_percent=level, profiler=profiler,
                exchange_layer=session.exchange_layer) as quantizer:
            logits = model(**inputs, output_attentions=True).logits
    if (quantizer.stats['op_count'] != 144 or quantizer.stats['C_words'] != 589824
            or quantizer.stats['layers'] != 12 or quantizer.stats['CPU_discarded_AV_calls'] != 0):
        raise ValueError('Chưa hoàn tất 144 AV của mức cắt tỉa đã chọn')
    stats = dict(quantizer.stats, prune_percent=level, INT8_AV=True)
    return dict(seconds=time.perf_counter()-start, logits=logits[0].tolist(),
                stats=stats, profile=profiler.snapshot(), prune_percent=level)


def checked_report(report):
    checked_level(report.get('prune_percent'))
    if report.get('stats', {}).get('prune_percent') != report['prune_percent']:
        raise ValueError('Mức cắt tỉa trong báo cáo không khớp lượt chạy')
    return b.checked_report(report)


def run_manual(programmer_log, text, output, *, prune_percent=60, execution_mode='full',
               manual_programming_confirmed=False, onprogress=None, caller_path=None):
    level = checked_level(prune_percent)
    if execution_mode not in ('fast', 'full'):
        raise ValueError('Chọn kiểm chứng đầy đủ hoặc demo nhanh')
    # Reuse the unchanged checked V60 release to pin the checkpoint, runtime,
    # SOF and wiring evidence. Do not falsify or rewrite its default profile.
    log = Path(programmer_log).resolve()
    candidate = log.with_suffix('.cdf')
    proof.active_chain = candidate if candidate.is_file() else None
    try:
        prepared = b.manual.prepare_manual(log, output, text,
            manual_programming_confirmed=manual_programming_confirmed, caller_path=caller_path)
    finally:
        proof.active_chain = None
    out = prepared['output']
    out.mkdir()
    bindings = prepared['source_input_sha256']
    for path in (Path(__file__), Path(proof.__file__), Path(b.__file__),
                 Path(ph.__file__), Path(b.qh.__file__),
                 HERE.parent/'runtime_pipeline_20261101/queued_host_guarded.py',
                 HERE.parent/'runtime_optimization/fast_quantizer.py'):
        bindings[str(path.resolve())] = b.bc.sha(path)
    selection = dict(prune_percent=level, profile=f'V{level}', INT8_AV=True,
        nominal_pruned_positions_per_head=4096*level//100,
        active_default_prune_percent=prepared['config']['pruning']['percent'],
        runtime_pruning_override=level != prepared['config']['pruning']['percent'],
        checkpoint_unchanged=True, SOF_unchanged=True)
    b.wc.save(out/'STARTED.json', dict(execution_mode=execution_mode, **selection,
        programming_proof=prepared['programming_proof'], source_sha256=bindings))
    if onprogress:
        onprogress(dict(stage='model', message=f'Đang nạp mô hình; mức đã chọn V{level}.', jobs_completed=0))
    session = device = proxy = None
    try:
        import active_model
        start = time.perf_counter()
        tokenizer, model = active_model.load_model(prepared['config'])
        load_seconds = time.perf_counter()-start
        text_start = time.perf_counter()
        device = rt.host.D2XXDevice.open(b.manual.SERIAL, b.manual.DLL, eeprom_245_confirmed=True)
        profiler = ProfileProfiler(level)
        proxy = ph.IOProxy(device, profiler)
        cls = FullProfileSession if execution_mode == 'full' else FastProfileSession
        session = cls(proxy, profiler, first_job_id=60_000_000, prune_percent=level,
                      onprogress=onprogress, **({'output':out} if execution_mode == 'full' else {}))
        result = run_profile_sentence(model, tokenizer, text, session, profiler, prune_percent=level)
        after_model_seconds = time.perf_counter()-text_start
        if session.operations != 144 or len(session.rows) != 144 or device.in_waiting != 0:
            raise ValueError('Thiếu phản hồi hoặc còn byte sau câu')
        rt.host.verify_bindings(bindings)
        logits = np.array(result['logits'], np.float32)
        probabilities = np.exp(logits-logits.max())
        probabilities = probabilities/probabilities.sum()
        prediction = int(logits.argmax())
        totals = {key:sum(row['metadata'][key] for row in session.rows)
                  for key in ('compute_cycles','kernel_cycles','prep_cycles','cpu_control_cycles','mac_count')}
        report = checked_report(dict(status='PASS_MANUAL_PRUNING_'+execution_mode.upper(),
            execution_mode=execution_mode,
            validation_level='PROTOCOL_AND_METADATA_NO_GOLDEN' if execution_mode == 'fast' else 'FULL_GOLDEN_AND_EVIDENCE',
            golden_checked=execution_mode == 'full', C_mismatches=0 if execution_mode == 'full' else None,
            jobs=144, C_words=589824, actual_device_responses_validated=True,
            actual_AUTO_C_injected=True, software_C_used=False, physical_FPGA_executed=True,
            FPGA_configuration_read_back=False, automatic_retry=False, **selection,
            text=text, prediction=prediction, classification=('NEGATIVE','POSITIVE')[prediction],
            logits=result['logits'], probabilities=probabilities.tolist(), stats=result['stats'],
            FPGA_counters=totals, exclusive_profile=result['profile'],
            programming_proof=prepared['programming_proof'], source_sha256=bindings,
            timing=dict(model_load_seconds=load_seconds,
                text_to_result_after_model_load_seconds=after_model_seconds,
                inference_validation_seconds=result['seconds'], FPGA_compute_seconds=totals['compute_cycles']/50000000,
                FPGA_time_nested_in_USB_wait=True),
            note='Selected V level affects Host preprocessing. V0 is INT8 AV, not FP32. Full checks C per AV, not dataset accuracy.'))
        b.wc.save(out/'per_job_results.json', session.rows)
        b.wc.save(out/'verification_report.json', report)
        if execution_mode == 'full':
            b.wc.save(out/'native_IO_calls.json', proxy.events)
        if onprogress:
            onprogress(dict(stage='done', message=f'V{level}: đủ 144 AV hợp lệ', jobs_completed=144, jobs_total=144))
        return report
    except BaseException:
        b.wc.save(out/'FAILED.json', dict(status='FAIL_MANUAL_PRUNING', **selection,
            error=traceback.format_exc(), current_jobs=len(session.rows) if session else 0,
            failure_stage=getattr(session, 'failure_stage', None), automatic_retry=False))
        if session:
            (out/'failed_request.bin').write_bytes(session.last_request)
            (out/'failed_response_partial.bin').write_bytes(bytes(session.last_response))
        if proxy:
            b.wc.save(out/'native_IO_calls_at_failure.json', proxy.events)
        raise
    finally:
        if device:
            device.close()
