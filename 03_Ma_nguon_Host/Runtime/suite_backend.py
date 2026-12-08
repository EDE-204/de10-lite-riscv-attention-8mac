"""Unified manual DE10 demo. Import does not open USB or program hardware.

All FPGA cases use the same measured request-window SOF. The CPU reference is
ordinary FP32 BERT; V0 still means INT8 AV without activation pruning.
"""
from dataclasses import asdict, dataclass
from pathlib import Path
from collections import Counter, defaultdict
import csv
import hashlib
import html
import json
import statistics
import shutil
import sys
import time
import traceback

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
for folder in (HERE.parent/'pruning_demo_20261102', HERE.parent/'four_policy_20261101'):
    if str(folder) not in sys.path:
        sys.path.insert(0, str(folder))
import profile_backend as profiles
from policy_wire import PolicyWire

b, ph, rt = profiles.b, profiles.ph, profiles.rt
LEVELS = profiles.LEVELS
POLICIES = ('Dense', 'SpMM', 'SpGEMM', 'AUTO')
PLANS = ('single', 'policies', 'pruning', 'transport', 'validation', 'all')
COUNTERS = ('kernel_cycles', 'prep_cycles', 'format_cycles', 'cpu_control_cycles',
            'compute_cycles', 'mac_count', 'engine_reads', 'engine_writes')


@dataclass(frozen=True)
class RunSpec:
    prune_percent: int = 60
    policy: int = 3
    transport: str = 'queued'
    validation: str = 'full'
    repeat: int = 1

    def __post_init__(self):
        profiles.checked_level(self.prune_percent)
        if type(self.policy) is not int or self.policy not in range(4):
            raise ValueError('Policy phải là Dense / SpMM / SpGEMM / AUTO')
        if self.transport not in ('serial', 'queued') or self.validation not in ('full', 'fast'):
            raise ValueError('Cách truyền hoặc mức kiểm chứng không hợp lệ')
        if type(self.repeat) is not int or not 1 <= self.repeat <= 10:
            raise ValueError('Số lượt lặp phải từ 1 đến 10')


def build_plan(kind='single', *, prune_percent=60, policy=3, transport='queued',
               validation='full', repeats=1):
    selected = RunSpec(prune_percent, policy, transport, validation)
    if kind not in PLANS or type(repeats) is not int or not 1 <= repeats <= 10:
        raise ValueError('Chọn bài chạy và số lượt lặp từ 1 đến 10')
    levels = LEVELS if kind in ('pruning', 'all') else (selected.prune_percent,)
    policies = range(4) if kind in ('policies', 'all') else (selected.policy,)
    transports = ('serial', 'queued') if kind in ('transport', 'all') else (selected.transport,)
    validations = ('full', 'fast') if kind == 'validation' else (selected.validation,)
    base = [RunSpec(v, p, t, c) for v in levels for p in policies
            for t in transports for c in validations]
    plan = []
    for repeat in range(1, repeats+1):
        # Rotate order between repeats, and record the actual order in reports.
        shift = (repeat-1) % len(base)
        for spec in base[shift:]+base[:shift]:
            plan.append(RunSpec(spec.prune_percent, spec.policy, spec.transport, spec.validation, repeat))
    return plan


class UnifiedSession(PolicyWire):
    def __init__(self, device, profiler, *, spec, output, onprogress=None, **kwargs):
        if not isinstance(spec, RunSpec):
            raise ValueError('Missing validated run specification')
        super().__init__(device, profiler, policy=spec.policy, **kwargs)
        self.spec, self.output, self.onprogress = spec, Path(output), onprogress
        self.window = 1 if spec.transport == 'serial' else 2
        self.failure_stage = 'before_first_request'

    def _send(self, job):
        self.failure_stage = 'send_request'
        # Retain the current frame even if its write fails halfway through.
        jid = self.first_job_id + len(self.rows) + len(self.queue)
        self.last_request = rt.host.codec.build_request(jid, self.policy, job['a'].tobytes(), job['b'].tobytes())
        super()._send(job)

    def _receive(self):
        self.failure_stage = 'receive_validate_protocol'
        item = self.queue[0]
        c = super()._receive()
        row = self.rows[-1]
        row.update(prune_percent=self.spec.prune_percent, transport=self.spec.transport,
                   validation=self.spec.validation)
        # The inherited parser already checked CRC, mode and every metadata
        # field. Read its validated first payload word without parsing C twice.
        row['actual_mode'] = int.from_bytes(self.last_response[16:20], 'little')
        if self.spec.validation == 'full':
            self.failure_stage = 'golden_and_evidence'
            with self.profiler.span('golden_C_and_evidence'):
                job = item['job']
                golden = job['a'].astype(np.int64) @ job['b'].astype(np.int64)
                mismatch = int(np.count_nonzero(c.astype(np.int64) != golden))
                row.update(golden_checked=True, C_mismatches=mismatch)
                folder = self.output/f'job_{len(self.rows)-1:03d}'
                folder.mkdir()
                (folder/'request.bin').write_bytes(item['request'])
                (folder/'response.bin').write_bytes(bytes(self.last_response))
                (folder/'C_received_int32.bin').write_bytes(c.astype('<i4').tobytes())
                if mismatch:
                    raise ValueError(f"C sai golden tại AV {job['op']}: {mismatch} phần tử")
        if self.onprogress and len(self.rows) % 12 == 0:
            self.onprogress(dict(stage='running', jobs_completed=len(self.rows), jobs_total=144,
                                 message=f'Đã nhận {len(self.rows)}/144 AV'))
        return c

    def exchange_layer(self, jobs):
        if self.failed or self.queue or len(jobs) != 12:
            raise ValueError('Mỗi layer cần 12 head và hàng đợi rỗng')
        result, next_job = [], 0
        try:
            while len(result) < 12:
                while next_job < 12 and len(self.queue) < self.window:
                    self._send(jobs[next_job])
                    next_job += 1
                result.append(self._receive())
            if self.device.in_waiting != 0:
                raise ValueError('Còn byte ngoài phản hồi sau layer')
            self.failure_stage = 'layer_complete'
            return result
        except BaseException:
            self.failed = True
            raise


def prediction(logits):
    logits = np.asarray(logits, np.float32)
    if logits.shape != (2,) or not np.isfinite(logits).all():
        raise ValueError('Logits phân loại không hợp lệ')
    prob = np.exp(logits-logits.max())
    prob /= prob.sum()
    pred = int(logits.argmax())
    return dict(prediction=pred, classification=('NEGATIVE', 'POSITIVE')[pred],
                probabilities=prob.tolist(), logits=logits.tolist())


def checked_case(report):
    if report.get('kind') == 'CPU_FP32':
        if report.get('physical_FPGA_executed') is not False or report.get('golden_checked') is not False:
            raise ValueError('FP32 CPU không phải lượt kiểm chứng FPGA')
        return report
    spec = RunSpec(**report['spec'])
    if (report.get('jobs') != 144 or report.get('C_words') != 589824 or
            report.get('actual_FPGA_C_injected') is not True or
            report.get('actual_device_responses_validated') is not True or
            report.get('software_C_used') is not False or report.get('physical_FPGA_executed') is not True):
        raise ValueError('Chưa đủ 144 AV thực tế và C FPGA đưa vào BERT')
    if report.get('stats', {}).get('prune_percent') != spec.prune_percent:
        raise ValueError('Thống kê cắt tỉa không khớp cấu hình')
    full = report['spec']['validation'] == 'full'
    if report.get('golden_checked') is not full or report.get('C_mismatches') != (0 if full else None):
        raise ValueError('Mức kiểm chứng và tuyên bố C không khớp')
    if not full and report.get('validation_level') != 'PROTOCOL_AND_METADATA_NO_GOLDEN':
        raise ValueError('Fast chưa đối chiếu C với golden')
    return report


def check_parity(report, references):
    """Only compare identical pruning/text; different V levels may change C."""
    key = report['spec']['prune_percent']
    identity = tuple(report[name] for name in ('AV_sha256', 'C_sha256', 'logits_float32_hex'))
    existed = key in references
    if existed and identity != references[key]:
        raise ValueError(f'Các cấu hình V{key} không cùng A/V hoặc khác C/logits; dừng so sánh')
    references.setdefault(key, identity)
    report['same_V_cross_case_parity'] = 'MATCH' if existed else 'REFERENCE'


def cpu_case(model, tokenizer, text, repeat=1):
    from base_model import encode
    start = time.perf_counter()
    inputs = encode(tokenizer, [text])
    with torch.inference_mode():
        logits = model(**inputs, output_attentions=True).logits[0].tolist()
    seconds = time.perf_counter()-start
    return checked_case(dict(kind='CPU_FP32', status='CPU_REFERENCE_COMPLETE', repeat=repeat,
        **prediction(logits), wall_seconds=seconds, physical_FPGA_executed=False, golden_checked=False,
        token_count=int(inputs['attention_mask'].sum()),
        timing_scope='Tokenizer + ordinary FP32 BERT CPU forward, model already loaded; no AV INT8 or pruning.'))


def grouped_summary(rows):
    groups = defaultdict(list)
    for row in rows:
        key = ('CPU_FP32',) if row['kind'] == 'CPU_FP32' else tuple(row['spec'][x] for x in
            ('prune_percent', 'policy', 'transport', 'validation'))
        groups[key].append(row)
    return [dict(configuration=list(key), count=len(items),
                 min_seconds=min(x['wall_seconds'] for x in items),
                 median_seconds=statistics.median(x['wall_seconds'] for x in items),
                 max_seconds=max(x['wall_seconds'] for x in items)) for key, items in groups.items()]


def save_results(out, rows, status, *, planned, extra=None):
    report = dict(status=status, planned_FPGA_cases=planned,
        completed_FPGA_cases=sum(r['kind'] == 'FPGA' for r in rows),
        completed_CPU_references=sum(r['kind'] == 'CPU_FP32' for r in rows),
        automatic_retry=False, rows=rows, statistics=grouped_summary(rows), **(extra or {}))
    b.wc.save(out/'suite_report.json', report)
    headings = ['case', 'profile', 'policy', 'transport', 'validation', 'repeat', 'classification',
                'probability', 'AV', 'kernel_ms', 'prep_ms', 'cpu_control_ms', 'compute_ms', 'wall_s', 'C_check']
    records = []
    for i, row in enumerate(rows, 1):
        cpu = row['kind'] == 'CPU_FP32'
        s = row.get('spec', {})
        ms = row.get('FPGA_milliseconds', {})
        records.append([i, 'FP32 CPU' if cpu else f"V{s['prune_percent']}",
            '—' if cpu else POLICIES[s['policy']], '—' if cpu else s['transport'],
            '—' if cpu else s['validation'], row.get('repeat', s.get('repeat')), row['classification'],
            f"{max(row['probabilities'])*100:.4f}%", '—' if cpu else row['jobs'],
            *[f'{ms[k]:.4f}' if k in ms else '—' for k in
              ('kernel_cycles', 'prep_cycles', 'cpu_control_cycles', 'compute_cycles')],
            f"{row['wall_seconds']:.6f}", '—' if cpu else ('0 sai khác' if row['golden_checked'] else 'Chưa golden')])
    with (out/'results.csv').open('w', newline='', encoding='utf-8-sig') as stream:
        writer = csv.writer(stream)
        writer.writerow(headings)
        writer.writerows(records)
    escape = lambda x: html.escape(str(x))
    body = ''.join('<tr>'+''.join('<td>'+escape(x)+'</td>' for x in r)+'</tr>' for r in records)
    stats = ''.join('<li>'+escape(f"{s['configuration']}: n={s['count']}; min / trung vị / max = "
        f"{s['min_seconds']:.4f} / {s['median_seconds']:.4f} / {s['max_seconds']:.4f} s")+'</li>' for s in report['statistics'])
    (out/'results.html').write_text('<!doctype html><meta charset="utf-8"><title>DE10 — Kết quả demo</title>'
        '<style>body{font:15px Segoe UI;margin:30px;color:#182b43}table{border-collapse:collapse;font-size:13px}'
        'td,th{padding:7px;border:1px solid #ccd8e3}th{background:#e7f1fa}li{margin:8px}</style>'
        '<h1>DE10-Lite — kết quả demo</h1><p>'+escape(status)+'</p>'
        '<p>Thời gian toàn câu: tokenizer + BERT phối hợp + trao đổi FPGA + mức kiểm chứng đã chọn; '
        'không gồm nạp mô hình, mở USB và tổng hợp báo cáo. Compute FPGA nằm trong thời gian trao đổi, '
        'không cộng thêm vào toàn câu. Full có đối chiếu golden và ghi minh chứng trong phạm vi đo. '
        'Không dùng thời gian full/fast để kết luận mode nhanh hơn. Không có warm-up riêng; xem thứ tự lượt chạy.</p>'
        '<table><tr>'+''.join('<th>'+escape(x)+'</th>' for x in headings)+'</tr>'+body+'</table>'
        '<h2>Thống kê thời gian toàn câu theo cấu hình</h2><ul>'+stats+'</ul>'
        '<p>V0 vẫn là INT8. Điểm softmax của một câu không phải accuracy trên tập dữ liệu. '
        'FP32 CPU khác đường số học với INT8 FPGA. RISC-V/FSM là phép thử riêng, cần SOF tương ứng.</p>', encoding='utf-8')
    return report


def _emit(callback, **event):
    if callback:
        callback(event)


def _bindings(prepared):
    result = prepared['source_input_sha256']
    for path in (Path(__file__), Path(profiles.__file__), Path(profiles.proof.__file__),
                 Path(b.__file__), Path(ph.__file__), Path(sys.modules[PolicyWire.__module__].__file__),
                 HERE.parent/'runtime_optimization/fast_quantizer.py'):
        result[str(path.resolve())] = b.bc.sha(path)
    return result


def run_suite(programmer_log, text, output, plan, *, include_fp32=True,
              manual_programming_confirmed=False, onprogress=None, cancel_event=None, caller_path=None):
    if not plan or len(plan) > 400 or not all(isinstance(x, RunSpec) for x in plan):
        raise ValueError('Bài chạy rỗng hoặc không hợp lệ')
    if type(include_fp32) is not bool:
        raise ValueError('Đối chứng FP32 không hợp lệ')
    log = Path(programmer_log).resolve()
    candidate = log.with_suffix('.cdf')
    profiles.proof.active_chain = candidate if candidate.is_file() else None
    try:
        prepared = b.manual.prepare_manual(log, output, text,
            manual_programming_confirmed=manual_programming_confirmed, caller_path=caller_path)
    finally:
        profiles.proof.active_chain = None
    out = prepared['output']
    estimated_bytes = sum(8_000_000 for spec in plan if spec.validation == 'full') + 20_000_000
    if shutil.disk_usage(out.parent).free < estimated_bytes:
        raise ValueError('Không đủ chỗ lưu minh chứng của bài chạy; giảm số lượt hoặc chọn nhanh')
    out.mkdir()
    bindings = _bindings(prepared)
    common = dict(text=text, plan=[asdict(x) for x in plan], include_fp32=include_fp32,
        programming_proof=prepared['programming_proof'], source_sha256=bindings,
        same_SOF_for_all_FPGA_cases=True, FPGA_configuration_read_back=False,
        model_load_excluded_from_wall=True, warmup_performed=False)
    b.wc.save(out/'STARTED.json', common)
    rows, references, cpu_repeats = [], {}, set()
    session = device = proxy = None
    cancelled = lambda: cancel_event is not None and cancel_event.is_set()
    try:
        import active_model
        _emit(onprogress, stage='model', message='Đang nạp checkpoint; thời gian nạp ghi riêng.')
        started = time.perf_counter()
        tokenizer, model = active_model.load_model(prepared['config'])
        common['model_load_seconds'] = time.perf_counter()-started
        rt.host.verify_bindings(bindings)
        if not cancelled():
            device = rt.host.D2XXDevice.open(b.manual.SERIAL, b.manual.DLL, eeprom_245_confirmed=True)
            if device.in_waiting != 0:
                raise ValueError('USB có dữ liệu tồn trước lượt chạy; dừng, không purge hoặc tự thử lại')
        for index, spec in enumerate(plan):
            if cancelled():
                break
            if include_fp32 and spec.repeat not in cpu_repeats:
                _emit(onprogress, stage='cpu', message=f'Đối chứng FP32 CPU, lượt {spec.repeat}')
                row = cpu_case(model, tokenizer, text, spec.repeat)
                rows.append(row)
                cpu_repeats.add(spec.repeat)
                save_results(out, rows, 'RUNNING', planned=len(plan), extra=common)
                _emit(onprogress, stage='result', result=row)
            if cancelled():
                break
            folder = out/f'case_{index+1:03d}_V{spec.prune_percent}_{POLICIES[spec.policy]}_{spec.transport}_{spec.validation}_r{spec.repeat}'
            folder.mkdir()
            profiler = profiles.ProfileProfiler(spec.prune_percent)
            proxy = ph.IOProxy(device, profiler)
            def progress(event):
                _emit(onprogress, **dict(event, case_index=index+1, case_total=len(plan),
                    message=f"{index+1}/{len(plan)} · V{spec.prune_percent} {POLICIES[spec.policy]} · "+event['message']))
            session = UnifiedSession(proxy, profiler, spec=spec, output=folder,
                first_job_id=70_000_000+index*1000, onprogress=progress)
            progress(dict(stage='running', jobs_completed=0, message='Bắt đầu câu'))
            result = profiles.run_profile_sentence(model, tokenizer, text, session, profiler,
                                                   prune_percent=spec.prune_percent)
            if session.operations != 144 or len(session.rows) != 144 or session.queue or device.in_waiting != 0:
                raise ValueError('Thiếu AV hoặc còn dữ liệu sau câu')
            totals = {key: sum(row['metadata'][key] for row in session.rows) for key in COUNTERS}
            row = checked_case(dict(kind='FPGA', status='COMPLETE', case_index=index+1, spec=asdict(spec),
                **prediction(result['logits']), jobs=144, C_words=589824,
                actual_device_responses_validated=True, actual_FPGA_C_injected=True,
                physical_FPGA_executed=True, software_C_used=False,
                golden_checked=spec.validation == 'full', C_mismatches=0 if spec.validation == 'full' else None,
                validation_level='FULL_GOLDEN_AND_EVIDENCE' if spec.validation == 'full' else 'PROTOCOL_AND_METADATA_NO_GOLDEN',
                wall_seconds=result['seconds'], stats=result['stats'], exclusive_profile=result['profile'],
                FPGA_counters=totals, FPGA_milliseconds={key: value/50000 for key, value in totals.items() if key.endswith('_cycles')},
                actual_mode_counts={POLICIES[k]: v for k, v in sorted(Counter(r['actual_mode'] for r in session.rows).items())},
                AV_sha256=hashlib.sha256(b''.join(session.inputs)).hexdigest(),
                C_sha256=hashlib.sha256(b''.join(c.astype('<i4').tobytes() for c in session.received)).hexdigest(),
                logits_float32_hex=np.asarray(result['logits'], dtype='<f4').tobytes().hex(),
                output=str(folder), FPGA_time_nested_in_USB_wait=True))
            check_parity(row, references)
            rt.host.verify_bindings(bindings)
            b.wc.save(folder/'per_job_results.json', session.rows)
            b.wc.save(folder/'case_report.json', row)
            if spec.validation == 'full':
                b.wc.save(folder/'native_IO_calls.json', proxy.events)
            rows.append(row)
            save_results(out, rows, 'RUNNING', planned=len(plan), extra=common)
            _emit(onprogress, stage='result', result=row)
            session = proxy = None
        complete = sum(r['kind'] == 'FPGA' for r in rows) == len(plan)
        rt.host.verify_bindings(bindings)
        return save_results(out, rows, 'COMPLETE' if complete else 'STOPPED_BETWEEN_SENTENCES', planned=len(plan), extra=common)
    except BaseException:
        failure = dict(error=traceback.format_exc(), jobs_received=len(session.rows) if session else 0,
                       failure_stage=getattr(session, 'failure_stage', 'prepare_model_or_USB'), automatic_retry=False)
        b.wc.save(out/'FAILED.json', failure)
        if session:
            (out/'failed_request.bin').write_bytes(session.last_request)
            (out/'failed_response_partial.bin').write_bytes(session.last_response)
            b.wc.save(out/'partial_per_job_results.json', session.rows)
        if proxy:
            b.wc.save(out/'native_IO_calls_at_failure.json', proxy.events)
        save_results(out, rows, 'FAILED', planned=len(plan), extra=dict(common, failure=failure))
        raise
    finally:
        if device:
            device.close()


def run_cpu_only(text, output, *, repeats=1, onprogress=None, cancel_event=None):
    if not text.strip() or type(repeats) is not int or not 1 <= repeats <= 10:
        raise ValueError('Nhập câu và số lượt lặp 1–10')
    out = Path(output).resolve()
    if out.parent != (ROOT/'output/verification').resolve() or not out.name.startswith('ft232h_') or out.exists():
        raise ValueError('Thư mục kết quả phải mới trong output/verification/ft232h_*')
    out.mkdir()
    rows = []
    try:
        import active_model
        config = active_model.checked_config(verify_runtime=True)
        _emit(onprogress, stage='model', message='Nạp mô hình cho đối chứng CPU; không mở USB.')
        start = time.perf_counter()
        tokenizer, model = active_model.load_model(config)
        load_seconds = time.perf_counter()-start
        for repeat in range(1, repeats+1):
            if cancel_event is not None and cancel_event.is_set():
                break
            row = cpu_case(model, tokenizer, text, repeat)
            rows.append(row)
            _emit(onprogress, stage='result', result=row)
        return save_results(out, rows, 'CPU_COMPLETE' if len(rows) == repeats else 'CPU_STOPPED', planned=0,
            extra=dict(text=text, requested_CPU_repeats=repeats, USB_opened=False, physical_FPGA_executed=False,
                       model_load_seconds=load_seconds, checkpoint=config['checkpoint']))
    except BaseException:
        save_results(out, rows, 'FAILED', planned=0, extra=dict(error=traceback.format_exc(), USB_opened=False))
        raise
