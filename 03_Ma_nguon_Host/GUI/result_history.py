"""Local display history only. No model, USB, JTAG or measurement changes."""
from contextlib import contextmanager
from copy import deepcopy
from datetime import datetime
import json
import math
import os
from pathlib import Path
import sqlite3
import uuid


def _path_key(path):
    return os.path.normcase(os.path.abspath(str(path)))


def check_row(row):
    """Only completed, displayable records belong in the result table."""
    if not isinstance(row, dict) or row.get('kind') not in ('FPGA', 'CPU_FP32'):
        raise ValueError('Loại kết quả không hợp lệ')
    if row.get('status') not in (None, 'COMPLETE', 'CPU_REFERENCE_COMPLETE'):
        raise ValueError('Kết quả chưa hoàn tất')
    if not isinstance(row.get('classification'), str):
        raise ValueError('Thiếu nhãn kết quả')
    probabilities = row.get('probabilities')
    if not isinstance(probabilities, list) or not probabilities:
        raise ValueError('Thiếu điểm phân loại')
    for value in [row.get('wall_seconds'), *probabilities]:
        if not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
            raise ValueError('Giá trị kết quả không hợp lệ')
    if row['kind'] == 'FPGA':
        if (row.get('architecture') != '8MAC' or row.get('lanes') != 8 or
                row.get('SOF_sha256') != 'a67527fd51403d074a1869c15f5df5fba9b27b6c2d063e09fe5967d536d865da' or
                row.get('tree_sha256') != '9433a2411fa87b9bf2e26ad172aa66275551a9b927cf295fcfd72973cfd3a033'):
            raise ValueError('Lịch sử tám MAC từ chối kết quả thiếu/sai nhận dạng kiến trúc, SOF hoặc AUTO')
        spec = row.get('spec', {})
        if (spec.get('policy') not in range(4) or
                spec.get('transport') not in ('serial', 'queued') or
                spec.get('validation') not in ('full', 'fast') or
                not isinstance(spec.get('prune_percent'), int)):
            raise ValueError('Cấu hình kết quả không hợp lệ')
        for field in ('kernel_cycles', 'compute_cycles'):
            value = row.get('FPGA_milliseconds', {}).get(field)
            if not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
                raise ValueError('Thiếu bộ đếm FPGA hợp lệ')
        if not isinstance(row.get('golden_checked'), bool):
            raise ValueError('Thiếu phạm vi kiểm chứng')


def history_row(row, *, text='', output_dir='', completed_at=None, ordinal=None):
    check_row(row)
    result = deepcopy(row)
    meta = dict(result.get('_gui_history', {}))
    source = str(output_dir or meta.get('output_dir', ''))
    if not meta.get('key'):
        if row.get('output'):
            key = 'case:' + _path_key(row['output'])
        elif source:
            repeat = row.get('repeat', row.get('spec', {}).get('repeat', ordinal))
            key = f"suite:{_path_key(source)}:{row['kind']}:{repeat}"
        else:
            key = 'local:' + uuid.uuid4().hex
        meta['key'] = key
    meta.setdefault('text', text)
    meta.setdefault('output_dir', source)
    meta.setdefault('completed_at', completed_at or datetime.now().astimezone().isoformat(timespec='seconds'))
    result['_gui_history'] = meta
    return result


class ResultHistory:
    def __init__(self, path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self._connection() as db:
            db.execute('CREATE TABLE IF NOT EXISTS results '
                       '(record_key TEXT PRIMARY KEY, completed_at TEXT NOT NULL, payload TEXT NOT NULL)')
            db.execute('CREATE TABLE IF NOT EXISTS imported_reports '
                       '(path TEXT PRIMARY KEY, signature TEXT NOT NULL)')
            db.execute('CREATE TABLE IF NOT EXISTS deleted_results '
                       '(record_key TEXT PRIMARY KEY, deleted_at TEXT NOT NULL)')

    @contextmanager
    def _connection(self):
        db = sqlite3.connect(str(self.path), timeout=3)
        try:
            with db:
                yield db
        finally:
            db.close()

    def add(self, row):
        check_row(row)
        meta = row['_gui_history']
        payload = json.dumps(row, ensure_ascii=False, allow_nan=False)
        with self._connection() as db:
            if db.execute('SELECT 1 FROM deleted_results WHERE record_key=?',
                          (meta['key'],)).fetchone():
                return False
            cursor = db.execute('INSERT OR IGNORE INTO results VALUES (?, ?, ?)',
                                (meta['key'], meta['completed_at'], payload))
            return cursor.rowcount == 1

    def is_deleted(self, record_key):
        with self._connection() as db:
            return db.execute('SELECT 1 FROM deleted_results WHERE record_key=?',
                              (record_key,)).fetchone() is not None

    def delete(self, record_keys):
        """Remove display records and prevent report import from restoring them."""
        if isinstance(record_keys, str):
            raise ValueError('Cần danh sách mã kết quả')
        keys = tuple(dict.fromkeys(record_keys))
        if not all(isinstance(key, str) and key for key in keys):
            raise ValueError('Mã kết quả không hợp lệ')
        stamp = datetime.now().astimezone().isoformat(timespec='seconds')
        with self._connection() as db:
            db.executemany('INSERT OR IGNORE INTO deleted_results VALUES (?, ?)',
                           ((key, stamp) for key in keys))
            cursor = db.executemany('DELETE FROM results WHERE record_key=?',
                                    ((key,) for key in keys))
            return cursor.rowcount

    def clear(self, extra_keys=()):
        """Clear history only; original reports and measurements stay untouched."""
        if isinstance(extra_keys, str):
            raise ValueError('Cần danh sách mã kết quả')
        keys = tuple(dict.fromkeys(extra_keys))
        if not all(isinstance(key, str) and key for key in keys):
            raise ValueError('Mã kết quả không hợp lệ')
        stamp = datetime.now().astimezone().isoformat(timespec='seconds')
        with self._connection() as db:
            db.execute('INSERT OR IGNORE INTO deleted_results '
                       'SELECT record_key, ? FROM results', (stamp,))
            db.executemany('INSERT OR IGNORE INTO deleted_results VALUES (?, ?)',
                           ((key, stamp) for key in keys))
            return db.execute('DELETE FROM results').rowcount

    def load(self):
        with self._connection() as db:
            payloads = db.execute('SELECT payload FROM results ORDER BY completed_at, rowid').fetchall()
        rows = []
        for (payload,) in payloads:
            row = json.loads(payload)
            check_row(row)
            rows.append(row)
        return rows

    def import_reports(self, root):
        """Recover completed rows from original reports; never rewrite evidence."""
        imported, warnings = 0, []
        for report_path in sorted(Path(root).glob('ft232h_8mac_*/suite_report.json')):
            try:
                stat = report_path.stat()
                signature = f'{stat.st_mtime_ns}:{stat.st_size}'
                path_key = _path_key(report_path)
                with self._connection() as db:
                    saved = db.execute('SELECT signature FROM imported_reports WHERE path=?', (path_key,)).fetchone()
                if saved and saved[0] == signature:
                    continue
                report = json.loads(report_path.read_text(encoding='utf-8-sig'))
                if not isinstance(report, dict) or not isinstance(report.get('rows'), list):
                    raise ValueError('Báo cáo thiếu danh sách kết quả')
                completed_at = datetime.fromtimestamp(stat.st_mtime).astimezone().isoformat(timespec='seconds')
                for index, row in enumerate(report['rows']):
                    try:
                        if not isinstance(row, dict):
                            raise ValueError('Dòng kết quả không phải một bản ghi')
                        if row.get('status') not in ('COMPLETE', 'CPU_REFERENCE_COMPLETE'):
                            raise ValueError('Bỏ qua yêu cầu chưa hoàn tất')
                        decorated = history_row(row, text=report.get('text', ''),
                            output_dir=report_path.parent, completed_at=completed_at, ordinal=index)
                        decorated['_gui_history'].update(source_report=str(report_path),
                            suite_status=report.get('status'), time_source='original_report_mtime')
                        imported += self.add(decorated)
                    except (ValueError, KeyError, TypeError) as error:
                        warnings.append(f'{report_path.name}, dòng {index + 1}: {error}')
                with self._connection() as db:
                    db.execute('INSERT OR REPLACE INTO imported_reports VALUES (?, ?)', (path_key, signature))
            except (OSError, ValueError, TypeError) as error:
                warnings.append(f'{report_path}: {error}')
        return imported, warnings
