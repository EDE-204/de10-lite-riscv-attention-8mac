"""Manual GUI adapter for physically qualified eight-MAC AUTO, no import-time I/O.

The same exact-serial FT232H handle spans sync-mode initialization, ONE queue
clear, operator programming, and all measured forwards. Errors are terminal;
neither a failed request nor a startup is silently retried.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import asdict
from datetime import datetime, timezone
import ctypes
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import time
import traceback

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
# Legacy immutable proof modules resolve their captured source paths from the
# workspace root. Use that explicit base regardless of how the GUI is opened.
os.chdir(ROOT)
STAGE = HERE.parent / 'architecture_stage2_20261105'
sys.path.insert(0, str(STAGE))
import board2
import experiment2 as e
import startup2
import benchmark2

# The shared UI helpers only build plans/reports and load model code. None
# opens USB on import. Their old physical run_suite/prepare gates are NOT used.
sys.path.insert(0, str(HERE.parent / 'unified_demo_20261102'))
import suite_backend as suite

s = benchmark2.s
RunSpec, build_plan = suite.RunSpec, suite.build_plan
LEVELS, POLICIES = suite.LEVELS, suite.POLICIES
CHECKSUM = 0x019200BE
SOF_SHA = 'a67527fd51403d074a1869c15f5df5fba9b27b6c2d063e09fe5967d536d865da'
EXPERIMENT = HERE.parent / 'parallel_mac_20261113'
APPROVAL = EXPERIMENT / 'board/APPROVED_8MAC_AUTO.json'
MANIFEST_SHA = 'bddf870a4d86593bab86b0e4ca3a08f5501c06c79bb3084a64854d131367ae7e'
NATIVE = EXPERIMENT / 'work/native8_auto_01'
SOF = NATIVE / 'output_files/de10_lite_ft232h.sof'
ARCHITECTURE = '8MAC'
GUARDS = HERE / 'ONE_MAC_PRESERVED.json'
_qualified_adapter = None


def _module(name, path):
    import importlib.util
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    sys.modules[name] = result
    spec.loader.exec_module(result)
    return result



def require(test, message):
    if not test:
        raise ValueError(message)


def save(path, value):
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding='utf-8')


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def verify_old_unchanged():
    guards = e.read(GUARDS)
    for path, digest in guards.items():
        require(sha(path) == digest, 'Bản một MAC đối chứng đã thay đổi: ' + path)
    return guards


def selected_binding():
    """Validate approved source, native fit/STA, physical proofs and exact SOF."""
    global _qualified_adapter
    verify_old_unchanged()
    require(sha(APPROVAL) == MANIFEST_SHA, 'Quyết định chọn tám MAC đã thay đổi')
    approved_api = _module('_eight_gui_approved_read_only', EXPERIMENT / 'board/approved_8mac.py')
    approved, _qualified_adapter = approved_api.verify()
    binding = _qualified_adapter.binding('eight')
    selected = approved['selected']
    require(binding['lanes'] == 8 and binding['sof_sha256'] == sha(SOF) == SOF_SHA and
            int(binding['native_checksum'], 16) == CHECKSUM,
            'Sai nguồn/SOF/checksum tám MAC')
    require(binding['tree'] == selected['tree'] and binding['resources'] == selected['resources'],
            'Cây AUTO hoặc tài nguyên khác bản đã chọn')
    tree_path = _qualified_adapter.FROZEN
    return dict(binding, architecture=ARCHITECTURE, sof_path=str(SOF.resolve()),
                native_checksum=f'0x{CHECKSUM:08X}', tree_file=str(tree_path),
                tree_sha256=sha(tree_path), expected_raw_reads=2048,
                release_folder=str(EXPERIMENT), release_manifest_sha256=MANIFEST_SHA,
                release_manifest_path=str(APPROVAL))


def validate_programming(log_path, cdf_path, binding, *, confirmed, initialized_epoch):
    """Same short-log + exact native CDF gate as v5, plus startup freshness.

    CDF is never treated as readback. A short GUI Messages export has no file
    checksum; record that absence, retain measured checksum separately. If a
    native checksum line is present, reject any mismatch, never fall back.
    """
    require(confirmed is True, 'Cần xác nhận vừa nạp đúng SOF và chưa reset/tắt nguồn')
    require(type(initialized_epoch) in (float, int) and initialized_epoch > 0,
            'Chưa có lần khởi tạo FT232H trước khi nạp SOF')
    log, cdf = Path(log_path).resolve(), Path(cdf_path).resolve()
    require(log.is_file() and cdf.is_file(), 'Chọn đủ Messages và chain CDF vừa lưu')
    require(log != cdf, 'Messages và CDF phải là hai tệp riêng')
    for path in (log, cdf):
        require(path.stat().st_mtime >= initialized_epoch - 2,
                'Tệp cũ hơn lần khởi tạo USB; lưu lại Messages và CDF sau khi nạp: ' + str(path))
    require(sha(binding['sof_path']) == binding['sof_sha256'] == SOF_SHA,
            'SOF thay đổi sau bước khởi tạo')
    text, encoding = suite.b.manual.native_log_text(log.read_bytes())
    # Strict single 209060..209061 native operation, single correct IDCODE,
    # Configuring index1, no Error, success in native order.
    operation = suite.profiles.proof.chain.validate_short_operation(text)
    chain = suite.profiles.proof.chain.validate_native_chain(cdf, binding)
    events = list(re.finditer(
        r'Using programming file\s+([^\r\n]+?)\s+with checksum\s+0x([0-9a-f]+)\s+for device\s+([^\r\n]+)',
        text, re.I))
    if re.search(r'Using programming file', text, re.I):
        require(len(events) == 1, 'Dòng đường dẫn/checksum SOF native không hợp lệ hoặc có nhiều lượt')
        native, checksum, device = events[0].groups()
        require(native.strip().strip('"\'').replace('\\', '/').casefold() ==
                str(SOF.resolve()).replace('\\', '/').casefold() and
                '10m50daf484' in device.casefold(), 'Messages không trỏ đúng SOF/chip đã chọn')
        require(int(checksum, 16) == CHECKSUM, 'Checksum native phải là 0x019200BE')
    else:
        require(not events, 'Không thể diễn giải checksum native')
    return dict(schema='DE10_8MAC_MANUAL_PROGRAMMING_V1',
        proof_kind='GUI_NATIVE_MESSAGES_AND_EXACT_CHAIN',
        origin_scope='OPERATOR_ATTESTATION_LINKING_SINGLE_EXPORTED_OPERATION_TO_CURRENT_NATIVE_CDF',
        user_confirmed_manual_programming=True, native_process_exit_code=None,
        native_log_path=str(log), native_log_sha256=sha(log), native_log_encoding=encoding,
        sof_path=binding['sof_path'], sof_sha256=SOF_SHA,
        native_file_checksum_hex=f'0x{CHECKSUM:08X}' if events else None,
        checksum_scope='CHECKED_NATIVE_MESSAGES' if events else 'NOT_PRESENT_IN_SHORT_MESSAGES_OR_CDF',
        previously_measured_native_checksum=f'0x{CHECKSUM:08X}',
        FT232H_initialized_before_operator_programming=True,
        FPGA_configuration_read_back=False, **operation, **chain)


def golden_c(a, v):
    """Compute one 64x64 INT8 product with INT32 accumulation on the Host."""
    return a.astype(np.int32) @ v.astype(np.int32)


def cpu_sentence_reference(model, tokenizer, text, *, prune_percent):
    """Replay BERT using Host Golden C before a timed physical forward."""
    inputs = []
    matrices = []

    def exchange(job):
        a, v = job['a'], job['b']
        matrix = golden_c(a, v)
        inputs.append(a.tobytes() + v.tobytes())
        matrices.append(matrix)
        return matrix

    tokens = s.encode(tokenizer, [text])
    with s.torch.inference_mode(), s.ph.TrueAVOffloadQuantizer(
            model, exchange, prune_percent=prune_percent) as quantizer:
        logits = model(**tokens, output_attentions=True).logits.numpy().reshape(-1)
    require(len(inputs) == quantizer.stats['op_count'] == 144,
            'Tham chiếu toàn câu thiếu AV')
    return dict(AV=b''.join(inputs), C=np.stack(matrices), logits=logits)


class DemoSession(s.Session):
    """Use eight-lane metadata semantics; never use one-MAC reader formulas."""
    def __init__(self, *args, binding, onprogress=None, **kwargs):
        self.binding = binding
        self.onprogress = onprogress
        super().__init__(*args, **kwargs)

    def _receive(self):
        item = self.queue[0]
        self.last_request = item['request']
        self.last_response = bytearray()
        self.failure_stage = 'response_receive_or_validation'
        calls = dict(read_calls=0, write_calls=0, zero_progress_calls=0)
        header = self.wire._read_exact(16, item['deadline'], self.last_response.extend, calls)
        codec = s.e.codec
        version, command, jid, status, length = codec.RESPONSE_HEADER.unpack(header[2:])
        require(header[:2] == codec.RESPONSE_SYNC and version == 2 and command == 0x82 and
                jid == item['id'], 'Sai header/JobID; không đồng bộ lại gói lỗi')
        require(length == (0 if status else codec.RESPONSE_PAYLOAD_BYTES), 'Sai độ dài phản hồi')
        body = self.wire._read_exact(length + 2, item['deadline'], self.last_response.extend, calls)
        with self.profiler.span('protocol_and_validation'):
            job = item['job']
            a, v = job['a'], job['b']
            raw_av = a.tobytes() + v.tobytes()
            golden = golden_c(a, v) if self.full else None
            require(_qualified_adapter is not None, 'Chưa xác minh bản tám MAC')
            checked = _qualified_adapter.hardware().validate_response(
                header + body, raw_av, golden, item['id'], self.policy,
                self.binding['tree'], self.binding['lanes'])
            c, metadata = checked['C'], checked['metadata']
            self.rows.append(dict(job=len(self.rows), job_id=item['id'], policy=self.policy,
                layer=job['layer'], head=job['head'], op=job['op'], metadata=metadata,
                actual_mode=metadata['actual_mode'], C_words=4096,
                C_mismatches=0 if self.full else None, golden_checked=self.full))
            self.received.append(c.copy())
            self.inputs.append(raw_av)
            self.operations += 1
            self.frames.append((item['request'], bytes(self.last_response)))
            self.queue.pop(0)
            self.failure_stage = None
        if self.onprogress and len(self.rows) % 12 == 0:
            self.onprogress(dict(stage='running', jobs_completed=len(self.rows),
                                 message=f'Đã nhận {len(self.rows)}/144 AV hợp lệ'))
        return c


class ManualCampaign:
    """No automatic programming; operator owns power/wiring and SOF action."""
    def __init__(self, *, binding_factory=selected_binding, hardware_backend=None):
        self.binding_factory = binding_factory
        self.hardware_backend = hardware_backend or board2.previous
        self.device = None
        self.binding = None
        self.output = None
        self.state = 'NEW'
        self.proof = None
        self.initialized_epoch = None
        self.runtime = None
        self.next_run = 0
        self.running = False
        self.parity_by_text = {}

    def _event(self, name, **values):
        record = e.read(self.output / 'MANUAL_STARTUP.json')
        record['state'] = self.state
        record['events'].append(dict(event=name, UTC=datetime.now(timezone.utc).isoformat(), **values))
        save(self.output / 'MANUAL_STARTUP.json', record)

    def initialize(self, output):
        require(self.state in ('NEW', 'CLOSED') and self.device is None,
                'Phiên đã khởi tạo hoặc đang lỗi. Đóng phiên, khởi động nguội hai bo rồi tạo phiên mới')
        self.output = Path(output).resolve()
        require(not self.output.exists(), 'Cần thư mục minh chứng khởi tạo mới')
        self.binding = self.binding_factory()
        self.output.mkdir(parents=True)
        self.state = 'INITIALIZING'
        save(self.output / 'MANUAL_STARTUP.json', dict(state=self.state, events=[],
            initialization_order='FT232H_SYNC_then_ONCE_PURGE_then_OPERATOR_PROGRAMS_SOF',
            SOF_sha256=self.binding['sof_sha256'], automatic_retry=False,
            EEPROM_written=False, purge_during_jobs=False, programmed_by_backend=False))
        try:
            # open_device configures exactly one serial and logs handle ownership.
            self.device = startup2.open_device(self.output / 'USB_open', self.binding, self.hardware_backend)
            self._event('SYNC_MODE_CONFIGURED')
            fn = self.device.library.FT_Purge
            fn.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
            fn.restype = ctypes.c_uint32
            self._event('SINGLE_PURGE_REQUESTED_BEFORE_SOF', flags=3)
            code = int(fn(self.device.handle, 3))
            self.hardware_backend.ft.D2XXDevice._check(code, 'One startup FT_Purge before manual SOF')
            require(self.device.in_waiting == 0, 'USB còn dữ liệu sau bước xóa hàng đợi trước SOF')
            self.initialized_epoch = time.time()
            self.state = 'WAITING_FOR_PROGRAMMING'
            self.proof = None
            self._event('WAITING_FOR_OPERATOR_PROGRAMMING', FT_STATUS=code,
                        initialized_epoch=self.initialized_epoch)
            return self.binding
        except BaseException:
            self.state = 'FAULT'
            self._event('INITIALIZATION_FAILED_NO_RETRY', error=traceback.format_exc(), USB_held_open=self.device is not None)
            raise

    def accept_programming(self, log_path, cdf_path, *, confirmed):
        require(self.state == 'WAITING_FOR_PROGRAMMING' and self.device is not None and not self.device.closed,
                'Khởi tạo USB trước, sau đó nạp SOF thủ công; giữ nguyên USB mở')
        # An incorrect selected evidence file may be corrected without touching
        # the USB configuration. It never permits running an unproved image.
        proof = validate_programming(log_path, cdf_path, self.binding, confirmed=confirmed,
                                     initialized_epoch=self.initialized_epoch)
        require(self.device.in_waiting == 0, 'USB có byte ngoài dự kiến trước job; cần khởi động nguội')
        self.proof = proof
        self.state = 'READY'
        save(self.output / 'PROGRAMMING_PROOF.json', proof)
        self._event('OPERATOR_PROGRAMMING_ACCEPTED', proof_sha256=sha(self.output / 'PROGRAMMING_PROOF.json'))
        return proof

    def close(self):
        require(not self.running, 'Đợi câu hiện tại kết thúc trước khi đóng USB')
        if self.device is not None and not self.device.closed:
            self.device.close()
        self.device = None
        self.proof = None
        self.state = 'CLOSED'
        if self.output is not None:
            self._event('USB_CLOSED_EXPLICITLY')

    def _runtime(self, progress):
        if self.runtime is None:
            progress(dict(stage='model', message='Nạp checkpoint; không nằm trong thời gian toàn câu.'))
            begin = time.perf_counter()
            config = s.active_model.checked_config(verify_runtime=True)
            tokenizer, model = s.active_model.load_model(config)
            self.runtime = (config, tokenizer, model, time.perf_counter() - begin)
        return self.runtime

    def run_suite(self, text, output, plan, *, include_fp32=True, onprogress=None, cancel_event=None):
        require(self.state == 'READY' and self.device is not None and not self.device.closed and self.proof,
                'Chưa sẵn sàng: khởi tạo FT232H, nạp đúng SOF rồi xác nhận Messages/CDF')
        require(not self.running and text.strip() and plan and len(plan) <= 400 and
                all(isinstance(item, RunSpec) for item in plan), 'Bài chạy không hợp lệ hoặc phiên đang bận')
        out = Path(output).resolve()
        require(not out.exists(), 'Thư mục kết quả phải mới')
        out.mkdir(parents=True)
        emit = onprogress or (lambda event: None)
        cancelled = lambda: cancel_event is not None and cancel_event.is_set()
        rows, references, cpu_repeats = [], {}, set()
        parity = self.parity_by_text.setdefault(text, {})
        session = None
        self.running = True
        common, source_hashes = {}, {}
        try:
            common = dict(text=text, architecture=ARCHITECTURE, lanes=8, tree_sha256=self.binding['tree_sha256'], plan=[asdict(item) for item in plan], same_SOF_for_all_FPGA_cases=True,
                programming_proof=self.proof, startup_folder=str(self.output), SOF_sha256=SOF_SHA,
                selected_native_checksum=f'0x{CHECKSUM:08X}', release_manifest_sha256=MANIFEST_SHA,
                model_load_excluded_from_wall=True, warmup_performed=False,
                FT232H_handle_retained_between_sentences=True, retry_policy="NO_AUTOMATIC_RETRY",
                FPGA_configuration_read_back=False, validation_evidence_written_after_timer=True,
                timer_scope='TOKENIZE_TRUE_BERT_OFFLOAD_PROTOCOL_SELECTED_VALIDATION; NO_MODEL_LOAD_STARTUP_REPORT_WRITE',
                old_GUI_unchanged=verify_old_unchanged())
            source_paths = [Path(__file__), HERE / 'demo_eight_gui.pyw', STAGE / 'startup2.py',
                            STAGE / 'board2.py', Path(s.__file__), Path(s.ph.__file__),
                            Path(suite.profiles.__file__), Path(suite.__file__), Path(self.binding['tree_file'])]
            source_hashes = {str(path): sha(path) for path in source_paths}
            common['source_sha256'] = source_hashes
            save(out / 'STARTED.json', common)
            require(sha(SOF) == SOF_SHA, 'SOF thay đổi sau khi nạp')
            require(self.device.in_waiting == 0, 'USB còn dữ liệu trước bài; không tự xóa hoặc thử lại')
            config, tokenizer, model, load_seconds = self._runtime(emit)
            common['model_load_seconds_first_session_load'] = load_seconds
            common['checkpoint'] = config['checkpoint']
            for index, spec in enumerate(plan):
                if cancelled():
                    break
                if include_fp32 and spec.repeat not in cpu_repeats:
                    emit(dict(stage='cpu', message=f'Đối chứng FP32 CPU, lượt {spec.repeat}'))
                    row = suite.cpu_case(model, tokenizer, text, spec.repeat)
                    rows.append(row); cpu_repeats.add(spec.repeat)
                    emit(dict(stage='result', result=row))
                if cancelled():
                    break
                folder = out / f'case_{index + 1:03d}_V{spec.prune_percent}_{POLICIES[spec.policy]}_{spec.transport}_{spec.validation}_r{spec.repeat}'
                folder.mkdir()
                ref = None
                if spec.validation == 'full':
                    key = spec.prune_percent
                    if key not in references:
                        emit(dict(stage='reference', message=f'Tạo tham chiếu C bằng INT32 với A/V INT8 V{key} trên CPU, ngoài thời gian đo.'))
                        references[key] = cpu_sentence_reference(model, tokenizer, text, prune_percent=key)
                    ref = references[key]
                profiler = suite.profiles.ProfileProfiler(spec.prune_percent)
                def progress(event):
                    emit(dict(event, message=f'{index + 1}/{len(plan)} · V{spec.prune_percent} {POLICIES[spec.policy]} · ' + event['message']))
                self.next_run += 1
                session = DemoSession(self.device, profiler, first_job_id=700_000_000 + self.next_run * 1000,
                    policy=spec.policy, window=1 if spec.transport == 'serial' else 2,
                    full=spec.validation == 'full', binding=self.binding, tree=self.binding['tree'], expected_raw_reads=2048,
                    onprogress=progress)
                self._event('SENTENCE_STARTED', run=self.next_run, spec=asdict(spec), output=str(folder))
                result = suite.profiles.run_profile_sentence(model, tokenizer, text, session, profiler,
                                                             prune_percent=spec.prune_percent)
                require(session.operations == len(session.rows) == len(session.frames) == 144 and
                        not session.queue and self.device.in_waiting == 0, 'Thiếu AV hoặc còn dữ liệu cuối câu')
                c = np.stack(session.received).astype('<i4')
                logits = np.asarray(result['logits'], dtype='<f4')
                logits_checked = False
                if ref is not None:
                    require(np.array_equal(c, ref['C']) and b''.join(session.inputs) == ref['AV'], 'C hoặc A/V toàn câu khác tham chiếu')
                    require(np.array_equal(logits.view(np.uint32), ref['logits'].view(np.uint32)), 'Logits khác tham chiếu INT8 cùng mức V')
                    logits_checked = True
                totals = {key: sum(row['metadata'][key] for row in session.rows) for key in suite.COUNTERS}
                row = suite.checked_case(dict(kind='FPGA', status='COMPLETE', architecture=ARCHITECTURE, lanes=8, tree_sha256=self.binding['tree_sha256'], case_index=index + 1,
                    spec=asdict(spec), **suite.prediction(result['logits']), jobs=144, C_words=589824,
                    actual_device_responses_validated=True, actual_FPGA_C_injected=True,
                    physical_FPGA_executed=True, software_C_used=False, golden_checked=ref is not None,
                    C_mismatches=0 if ref is not None else None, logits_bit_exact=logits_checked,
                    golden_matmul_dtype='INT32' if ref is not None else None,
                    validation_level='FULL_GOLDEN_AND_EVIDENCE' if ref is not None else 'PROTOCOL_AND_METADATA_NO_GOLDEN',
                    wall_seconds=result['seconds'], stats=result['stats'], exclusive_profile=result['profile'],
                    FPGA_counters=totals, FPGA_milliseconds={key: value / 50000 for key, value in totals.items() if key.endswith('_cycles')},
                    actual_mode_counts={POLICIES[key]: val for key, val in sorted(Counter(r['metadata']['actual_mode'] for r in session.rows).items())},
                    AV_sha256=hashlib.sha256(b''.join(session.inputs)).hexdigest(),
                    C_sha256=hashlib.sha256(c.tobytes()).hexdigest(), logits_float32_hex=logits.tobytes().hex(),
                    output=str(folder), FPGA_time_nested_in_USB_wait=True, SOF_sha256=SOF_SHA))
                # Outside the measured forward: compare the exact A/V, C and
                # logits identity for a text/V level across policies, windows,
                # validation profiles and repeats on this same campaign.
                suite.check_parity(row, parity)
                save(folder / 'case_report.json', row)
                save(folder / 'per_job_results.json', session.rows)
                if ref is not None:
                    with gzip.open(folder / 'request_response_frames.jsonl.gz', 'xt', encoding='ascii') as stream:
                        for request, response in session.frames:
                            stream.write(json.dumps(dict(request=request.hex(), response=response.hex())) + '\n')
                    (folder / 'received_C_int32.bin').write_bytes(c.tobytes())
                    save(folder / 'reference_identity.json', dict(AV_sha256=hashlib.sha256(ref['AV']).hexdigest(),
                        C_sha256=hashlib.sha256(ref['C'].astype('<i4').tobytes()).hexdigest(),
                        logits_float32_hex=ref['logits'].astype('<f4').tobytes().hex(), CPU_reference_only=True,
                        golden_matmul_dtype='INT32',
                        physical_FPGA_executed=False, software_C_used_for_physical_forward=False))
                rows.append(row)
                suite.save_results(out, rows, 'RUNNING', planned=len(plan), extra=common)
                emit(dict(stage='result', result=row))
                self._event('SENTENCE_COMPLETE', run=self.next_run, jobs=144, C_words=589824, output=str(folder))
                session = None
            for path, digest in source_hashes.items():
                require(sha(path) == digest, 'Nguồn đã đổi trong lúc chạy: ' + path)
            require(sha(SOF) == SOF_SHA and sha(self.binding['release_manifest_path']) == MANIFEST_SHA,
                    'Ảnh SOF hoặc manifest thay đổi trong lúc chạy')
            verify_old_unchanged()
            complete = sum(row['kind'] == 'FPGA' for row in rows) == len(plan)
            report = suite.save_results(out, rows, 'COMPLETE' if complete else 'STOPPED_BETWEEN_SENTENCES', planned=len(plan), extra=common)
            # Correct the old report helper's full-mode timing prose: this new
            # GUI writes files after the inference timer for both profiles.
            html = out / 'results.html'
            html.write_text(html.read_text(encoding='utf-8').replace(
                'Full có đối chiếu golden và ghi minh chứng trong phạm vi đo.',
                'Full đối chiếu golden từng AV trong thời gian đo; ghi tệp và đối chiếu logits toàn câu ở ngoài thời gian đo.'), encoding='utf-8')
            return report
        except BaseException:
            self.state = 'FAULT'
            failure = dict(error=traceback.format_exc(), completed_cases=sum(row['kind'] == 'FPGA' for row in rows),
                jobs_received=len(session.rows) if session else 0,
                failure_stage=getattr(session, 'failure_stage', 'setup_or_model'), automatic_retry=False,
                USB_held_open=self.device is not None and not self.device.closed,
                recovery='Đóng phiên, rút USB hai bo ít nhất 5 giây, cắm lại; khởi tạo USB rồi nạp SOF lại. Không bấm chạy lại.')
            save(out / 'FAILED.json', failure)
            if session:
                (out / 'failed_request.bin').write_bytes(session.last_request)
                (out / 'failed_response_partial.bin').write_bytes(session.last_response)
                save(out / 'partial_per_job_results.json', session.rows)
            suite.save_results(out, rows, 'FAILED', planned=len(plan), extra=dict(common, failure=failure))
            self._event('TERMINAL_FAILURE_USB_HELD_NO_RETRY', **failure)
            raise
        finally:
            self.running = False


def run_cpu_only(*args, **kwargs):
    return suite.run_cpu_only(*args, **kwargs)


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--check-binding', action='store_true', help='Read-only; never opens USB')
    args = parser.parse_args()
    if args.check_binding:
        binding = selected_binding()
        print(json.dumps({key: binding[key] for key in ('sof_path', 'sof_sha256', 'native_checksum', 'release_manifest_sha256', 'tree_file')}, indent=2))
    else:
        parser.print_help()
