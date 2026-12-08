"""Eight-MAC manual demo GUI. No import/startup USB or programming."""
from datetime import datetime
import importlib.util
import os
from pathlib import Path
import queue
import sys
import threading
import traceback
import tkinter as tk
from tkinter import filedialog, messagebox, scrolledtext, ttk
from result_history import ResultHistory, history_row

ROOT = Path(__file__).resolve().parents[4]
os.chdir(ROOT)  # Legacy proof paths are relative to the fixed workspace.
FOLDER = Path(__file__).resolve().parent
BACKEND = FOLDER/'eight_backend.py'
OUTPUT_ROOT = ROOT/'output'/'gui_8mac_reports'
HISTORY_FILE = ROOT/'output'/'gui_8mac_history.sqlite3'
SOF = ROOT/'hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/work/native8_auto_01/output_files/de10_lite_ft232h.sof'
PROGRAMMER = Path('C:/altera/24.1std/qprogrammer/bin64/quartus_pgmw.exe')
POLICIES = ('Dense', 'SpMM', 'SpGEMM', 'AUTO')
TRANSPORTS = {'Tuần tự': 'serial', 'Nạp chồng 2 request': 'queued'}
VALIDATIONS = {'Đầy đủ — golden C': 'full', 'Nhanh — giao thức/CRC': 'fast'}
PLAN_CHOICES = {
    'Một cấu hình đã chọn': 'single', 'So sánh 4 policy': 'policies',
    'So sánh 5 mức cắt tỉa': 'pruning', 'So sánh tuần tự / nạp chồng': 'transport',
    'So sánh đầy đủ / nhanh': 'validation', 'Toàn bộ 40 cấu hình (V × policy × cách truyền)': 'all'}


def backend_module():
    name = '_de10_eight_isolated_backend'
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, BACKEND)
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(name, None)
            raise
    return sys.modules[name]


class UnifiedDemo:
    def __init__(self, root, *, history_path=HISTORY_FILE, report_root=OUTPUT_ROOT):
        self.root = root
        root.title('Demo DE10-Lite — 8 MAC')
        root.geometry(f'{min(1240,root.winfo_screenwidth()-60)}x{min(900,root.winfo_screenheight()-80)}')
        root.minsize(980, 720)
        root.protocol('WM_DELETE_WINDOW', self.close)
        self.events = queue.Queue()
        self.cancel_event = threading.Event()
        self.busy = False
        self.last_output = None
        self.rows = []
        self.result_keys = set()
        self.history_path = Path(history_path)
        self.report_root = Path(report_root)
        self.history_store = None
        self.controls = []
        self.log_path = tk.StringVar()
        self.cdf_path = tk.StringVar()
        self.campaign = None
        self.confirmed = tk.BooleanVar(value=False)
        self.level = tk.StringVar(value='V60')
        self.policy = tk.StringVar(value='AUTO')
        self.transport = tk.StringVar(value='Nạp chồng 2 request')
        self.validation = tk.StringVar(value='Đầy đủ — golden C')
        self.plan = tk.StringVar(value='Một cấu hình đã chọn')
        self.repeats = tk.StringVar(value='1')
        self.include_cpu = tk.BooleanVar(value=False)
        self.metric = tk.StringVar(value='Toàn câu (s)')
        self.status = tk.StringVar(value='1. Khởi tạo USB → 2. Tự nạp SOF → 3. Xác nhận Messages/CDF → 4. Chạy đầy đủ, rồi nhanh.')
        self.answer = tk.StringVar(value='Chưa có kết quả')
        self.estimate = tk.StringVar()
        style = ttk.Style()
        style.theme_use('clam')
        style.configure('TLabel', font=('Segoe UI', 10))
        style.configure('TButton', font=('Segoe UI', 10), padding=5)
        style.configure('Title.TLabel', font=('Segoe UI', 18, 'bold'), foreground='#173a60')
        style.configure('Answer.TLabel', font=('Segoe UI', 13, 'bold'), foreground='#145a72')
        style.configure('Treeview', font=('Segoe UI', 10), rowheight=27)
        style.configure('Treeview.Heading', font=('Segoe UI', 10, 'bold'))
        box = ttk.Frame(root, padding=10)
        box.pack(fill='both', expand=True)
        ttk.Label(box, text='Demo DE10-Lite — 8 MAC', style='Title.TLabel').pack(anchor='w')
        ttk.Label(box, text='PicoRV32 · 8 MAC INT8 → INT32 · lõi 50 MHz · FT245 60 MHz · BERT T=64, 144 AV/câu').pack(anchor='w', pady=(2, 7))
        hardware = ttk.LabelFrame(box, text='Nạp phần cứng bằng Quartus Programmer', padding=7)
        hardware.pack(fill='x')
        self.hardware_details = ttk.Frame(hardware)
        self.hardware_details.pack(fill='x')
        self.hardware_compact = ttk.Frame(hardware)
        self.hardware_collapsed = False
        self.compact_status = tk.StringVar(value='SOF 019200BE · USB chưa sẵn sàng')
        ttk.Label(self.hardware_compact, textvariable=self.compact_status,
                  foreground='#145a72').pack(side='left', fill='x', expand=True)
        self.compact_close_button = ttk.Button(self.hardware_compact, text='Đóng phiên USB', command=self.close_usb)
        self.compact_close_button.pack(side='right', padx=(6, 0))
        ttk.Button(self.hardware_compact, text='Hiện thiết lập nạp',
                   command=lambda: self.set_hardware_collapsed(False)).pack(side='right')
        toolbar = ttk.Frame(self.hardware_details)
        toolbar.pack(fill='x')
        self.init_button = ttk.Button(toolbar, text='1. Khởi tạo USB', command=self.initialize_usb)
        self.init_button.pack(side='left', padx=(0, 5))
        self.close_usb_button = ttk.Button(toolbar, text='Đóng phiên USB', command=self.close_usb)
        self.close_usb_button.pack(side='left', padx=(0, 5))
        self.hardware_button = ttk.Button(toolbar, text='2. Mở Programmer', command=self.open_programmer)
        self.hardware_button.pack(side='left')
        # Hardware buttons use the campaign state, not only the run state.
        ttk.Button(toolbar, text='Thư mục SOF', command=lambda: self.open_path(SOF.parent)).pack(side='left', padx=5)
        ttk.Button(toolbar, text='Sao chép đường dẫn SOF', command=self.copy_sof).pack(side='left')
        ttk.Button(toolbar, text='Hướng dẫn', command=lambda: self.open_path(FOLDER/'HUONG_DAN_DEMO.md')).pack(side='right')
        ttk.Label(self.hardware_details, text='SOF: native8_auto_01 · checksum 019200BE · 8 MAC · AUTO ba lá · 34.826 LE · 119 M9K' ).pack(anchor='w', pady=(4, 0))
        line = ttk.Frame(self.hardware_details)
        line.pack(fill='x', pady=4)
        ttk.Label(line, text='Messages:').pack(side='left')
        self.log_entry = ttk.Entry(line, textvariable=self.log_path)
        self.log_entry.pack(side='left', fill='x', expand=True, padx=6)
        self.controls.append((self.log_entry, 'normal'))
        self.choose_button = ttk.Button(line, text='Chọn log…', command=self.choose_log)
        self.choose_button.pack(side='left')
        self.controls.append((self.choose_button, 'normal'))
        line_cdf = ttk.Frame(self.hardware_details)
        line_cdf.pack(fill='x', pady=(0, 4))
        ttk.Label(line_cdf, text='CDF:').pack(side='left')
        self.cdf_entry = ttk.Entry(line_cdf, textvariable=self.cdf_path)
        self.cdf_entry.pack(side='left', fill='x', expand=True, padx=6)
        self.controls.append((self.cdf_entry, 'normal'))
        self.cdf_button = ttk.Button(line_cdf, text='Chọn CDF…', command=self.choose_cdf)
        self.cdf_button.pack(side='left')
        self.controls.append((self.cdf_button, 'normal'))
        self.accept_button = ttk.Button(self.hardware_details, text='3. Kiểm tra và xác nhận đã nạp', command=self.accept_programming)
        self.accept_button.pack(anchor='e', side='right')
        self.confirm_box = ttk.Checkbutton(self.hardware_details, variable=self.confirmed,
            text='Vừa nạp SOF 019200BE đến 100% Successful sau bước 1; đã lưu Messages/CDF; chưa reset/tắt nguồn.',
            command=self.update_ready)
        self.confirm_box.pack(anchor='w')
        ttk.Button(self.hardware_details, text='Thu gọn thiết lập nạp',
                   command=lambda: self.set_hardware_collapsed(True)).pack(anchor='e', pady=(3, 0))
        self.controls.append((self.confirm_box, 'normal'))
        self.log_path.trace_add('write', self.log_changed)
        self.cdf_path.trace_add('write', self.log_changed)
        input_box = ttk.LabelFrame(box, text='Câu tiếng Anh cần phân loại (quá 64 token sẽ được cắt theo tokenizer)', padding=7)
        input_box.pack(fill='x', pady=7)
        self.text = tk.Text(input_box, height=2, wrap='word', font=('Segoe UI', 12), relief='solid', borderwidth=1)
        self.text.pack(fill='x')
        self.text.insert('1.0', 'The movie is bad, but I really like it.')
        self.text.bind('<KeyRelease>', lambda _: self.update_ready())
        options = ttk.Frame(box)
        options.pack(fill='x')
        self.combos = {}
        fields = [('V cắt tỉa', self.level, ('V0', 'V25', 'V50', 'V60', 'V75'), 7),
                  ('Policy', self.policy, POLICIES, 9),
                  ('Truyền request', self.transport, tuple(TRANSPORTS), 21),
                  ('Kiểm chứng', self.validation, tuple(VALIDATIONS), 23)]
        for column, (label, variable, values, width) in enumerate(fields):
            cell = ttk.Frame(options)
            cell.grid(row=0, column=column, sticky='ew', padx=(0, 8))
            ttk.Label(cell, text=label).pack(anchor='w')
            combo = ttk.Combobox(cell, textvariable=variable, values=values, width=width, state='readonly')
            combo.pack(fill='x')
            self.combos[label] = combo
            self.controls.append((combo, 'readonly'))
        options.columnconfigure(2, weight=1)
        options.columnconfigure(3, weight=1)
        row = ttk.Frame(box)
        row.pack(fill='x', pady=(6, 0))
        ttk.Label(row, text='Bài chạy:').pack(side='left')
        combo = ttk.Combobox(row, textvariable=self.plan, values=tuple(PLAN_CHOICES), state='readonly', width=47)
        combo.pack(side='left', padx=6)
        self.controls.append((combo, 'readonly'))
        ttk.Label(row, text='Lặp:').pack(side='left')
        self.repeat_choice = ttk.Combobox(row, textvariable=self.repeats, values=tuple(str(x) for x in range(1, 11)), state='readonly', width=3)
        self.repeat_choice.pack(side='left', padx=5)
        self.controls.append((self.repeat_choice, 'readonly'))
        check = ttk.Checkbutton(row, text='Thêm đối chứng FP32 CPU / lượt lặp', variable=self.include_cpu)
        check.pack(side='left', padx=8)
        self.controls.append((check, 'normal'))
        ttk.Label(box, textvariable=self.estimate, foreground='#426078').pack(anchor='w', pady=(4, 4))
        actions = ttk.Frame(box)
        actions.pack(fill='x')
        self.run_button = ttk.Button(actions, text='Chạy bài trên FPGA', command=lambda: self.start(False))
        self.run_button.pack(side='left')
        self.cpu_button = ttk.Button(actions, text='Chỉ chạy FP32 CPU', command=lambda: self.start(True))
        self.cpu_button.pack(side='left', padx=7)
        self.stop_button = ttk.Button(actions, text='Dừng sau câu hiện tại', command=self.stop, state='disabled')
        self.stop_button.pack(side='left')
        ttk.Button(actions, text='Mở kết quả', command=self.open_results).pack(side='right')
        self.bar = ttk.Progressbar(box, maximum=144)
        self.bar.pack(fill='x', pady=(7, 4))
        ttk.Label(box, textvariable=self.status, wraplength=1150).pack(anchor='w')
        ttk.Label(box, textvariable=self.answer, style='Answer.TLabel').pack(anchor='w', pady=(4, 5))
        notebook = ttk.Notebook(box)
        self.notebook = notebook
        notebook.pack(fill='both', expand=True)
        table_tab = ttk.Frame(notebook)
        notebook.add(table_tab, text='Kết quả từng cấu hình')
        self.history_status = tk.StringVar(value='Lịch sử tám MAC riêng; mỗi kết quả giữ SOF và cấu hình.')
        history_toolbar = ttk.Frame(table_tab)
        history_toolbar.grid(row=0, column=0, columnspan=2, sticky='ew', pady=(3, 5))
        ttk.Label(history_toolbar, textvariable=self.history_status).pack(side='left', fill='x', expand=True)
        self.clear_history_button = ttk.Button(history_toolbar, text='Xóa toàn bộ lịch sử',
                                               command=self.clear_history, state='disabled')
        self.clear_history_button.pack(side='right', padx=(5, 0))
        self.delete_history_button = ttk.Button(history_toolbar, text='Xóa dòng đã chọn',
                                                command=self.delete_selected_history, state='disabled')
        self.delete_history_button.pack(side='right', padx=(5, 0))
        columns = ('Kiến trúc', 'V', 'Policy', 'Truyền', 'Kiểm', 'Lặp', 'Kết quả', 'Điểm %', 'Kernel ms', 'Compute ms', 'Toàn câu s', 'C', 'Thời điểm', 'Câu nhập')
        self.table = ttk.Treeview(table_tab, columns=columns, show='headings', height=7)
        widths = (80, 65, 80, 95, 75, 40, 95, 75, 85, 90, 90, 105, 155, 300)
        for key, width in zip(columns, widths):
            self.table.heading(key, text=key)
            self.table.column(key, width=width, minwidth=width-10, stretch=True)
        self.table.grid(row=1, column=0, sticky='nsew')
        vs = ttk.Scrollbar(table_tab, orient='vertical', command=self.table.yview)
        hs = ttk.Scrollbar(table_tab, orient='horizontal', command=self.table.xview)
        vs.grid(row=1, column=1, sticky='ns')
        hs.grid(row=2, column=0, sticky='ew')
        self.table.configure(yscrollcommand=vs.set, xscrollcommand=hs.set)
        table_tab.rowconfigure(1, weight=1)
        table_tab.columnconfigure(0, weight=1)
        self.table.bind('<<TreeviewSelect>>', self.show_selected)
        chart_tab = ttk.Frame(notebook)
        notebook.add(chart_tab, text='Biểu đồ')
        line = ttk.Frame(chart_tab)
        line.pack(fill='x')
        ttk.Label(line, text='Đại lượng:').pack(side='left', padx=8)
        metric = ttk.Combobox(line, textvariable=self.metric, values=('Toàn câu (s)', 'Kernel (ms)', 'Compute (ms)'), state='readonly', width=16)
        metric.pack(side='left', pady=5)
        metric.bind('<<ComboboxSelected>>', lambda _: self.draw_chart())
        ttk.Label(line, text='40 kết quả gần nhất; xem câu nhập/cấu hình trước khi so sánh.').pack(side='left', padx=12)
        self.canvas = tk.Canvas(chart_tab, bg='white', highlightthickness=0)
        self.canvas.pack(fill='both', expand=True)
        self.canvas.bind('<Configure>', lambda _: self.draw_chart())
        log_tab = ttk.Frame(notebook)
        notebook.add(log_tab, text='Chi tiết / phạm vi đo')
        self.details = scrolledtext.ScrolledText(log_tab, height=6, font=('Consolas', 10), wrap='word', state='disabled')
        self.details.pack(fill='both', expand=True)
        footer = ttk.Label(box, text='V0 vẫn INT8 · Full đối chiếu 589.824 C/câu; Fast kiểm giao thức/CRC · Điểm % là softmax, không phải accuracy.',
                           foreground='#426078', wraplength=1100)
        # Reserve the footer before allocating the remaining height to tabs.
        footer.pack(side='bottom', fill='x', before=notebook, pady=(6, 0))
        for variable in (self.plan, self.repeats, self.include_cpu):
            variable.trace_add('write', lambda *_: self.update_estimate())
        self.update_estimate()
        self.update_ready()
        self.restore_history()
        root.after(100, self.poll)

    def restore_history(self):
        try:
            self.history_store = ResultHistory(self.history_path)
            imported, warnings = self.history_store.import_reports(self.report_root)
            for row in self.history_store.load():
                self.add_result(row, persist=False, restored=True)
            if self.rows:
                self.answer.set('Lịch sử gần nhất: ' + self.answer.get())
            self.draw_chart()
            self.append(f'Lịch sử: {len(self.rows)} kết quả đã lưu; khôi phục thêm {imported} từ báo cáo gốc. Không chạy lại FPGA.')
            for warning in warnings:
                self.append('Không nhập được một mục lịch sử: ' + warning)
            self.update_history_status()
        except Exception as error:
            self.history_store = None
            self.history_status.set('Chưa đọc/lưu được lịch sử; các báo cáo gốc vẫn giữ nguyên.')
            self.append('Lỗi lịch sử: ' + str(error))

    def update_history_status(self):
        self.history_status.set(f'{len(self.rows)} kết quả · Tự lưu lịch sử; chọn dòng để xem chi tiết.')
        self.update_history_actions()

    def update_history_actions(self):
        self.delete_history_button.configure(
            state='normal' if not self.busy and self.table.selection() else 'disabled')
        self.clear_history_button.configure(
            state='normal' if not self.busy and self.rows else 'disabled')

    def refresh_result_rows(self, rows):
        children = self.table.get_children()
        if children:
            self.table.delete(*children)
        self.rows = []
        self.result_keys = set()
        self.last_output = None
        self.answer.set('Chưa có kết quả')
        for row in rows:
            self.add_result(row, persist=False, restored=True)
        self.update_history_status()
        self.draw_chart()

    def delete_selected_history(self):
        if self.busy:
            return
        selected = self.table.selection()
        if not selected:
            messagebox.showinfo('Xóa lịch sử', 'Chọn ít nhất một dòng kết quả cần xóa.', parent=self.root)
            return
        keys = {self.rows[int(iid)]['_gui_history']['key'] for iid in selected}
        if not messagebox.askyesno('Xóa dòng đã chọn',
                f'Xóa {len(keys)} kết quả khỏi lịch sử?\nCác báo cáo và tệp minh chứng gốc vẫn được giữ nguyên.',
                default='no', parent=self.root):
            return
        try:
            if self.history_store is None:
                self.history_store = ResultHistory(self.history_path)
            self.history_store.delete(keys)
        except Exception as error:
            messagebox.showerror('Chưa xóa được lịch sử', str(error), parent=self.root)
            return
        remaining = [row for row in self.rows if row['_gui_history']['key'] not in keys]
        self.refresh_result_rows(remaining)
        self.append(f'Đã xóa {len(keys)} kết quả khỏi lịch sử. Báo cáo và minh chứng gốc được giữ nguyên.')

    def clear_history(self):
        if self.busy or not self.rows:
            return
        count = len(self.rows)
        if not messagebox.askyesno('Xóa toàn bộ lịch sử',
                f'Xóa toàn bộ {count} kết quả khỏi lịch sử?\nCác báo cáo và tệp minh chứng gốc vẫn được giữ nguyên.',
                default='no', parent=self.root):
            return
        try:
            if self.history_store is None:
                self.history_store = ResultHistory(self.history_path)
            self.history_store.clear(row['_gui_history']['key'] for row in self.rows)
        except Exception as error:
            messagebox.showerror('Chưa xóa được lịch sử', str(error), parent=self.root)
            return
        self.refresh_result_rows([])
        self.append(f'Đã xóa toàn bộ {count} kết quả khỏi lịch sử. Báo cáo và minh chứng gốc được giữ nguyên.')

    def set_hardware_collapsed(self, collapsed):
        self.hardware_collapsed = bool(collapsed)
        if self.hardware_collapsed:
            self.hardware_details.pack_forget()
            self.hardware_compact.pack(fill='x')
        else:
            self.hardware_compact.pack_forget()
            self.hardware_details.pack(fill='x')

    def append(self, text):
        self.details.configure(state='normal')
        self.details.insert('end', text+'\n')
        self.details.see('end')
        self.details.configure(state='disabled')

    def open_path(self, path):
        try:
            os.startfile(str(path))
        except Exception as error:
            messagebox.showerror('Không mở được', str(error), parent=self.root)

    def copy_sof(self):
        self.root.clipboard_clear()
        self.root.clipboard_append(str(SOF))
        self.status.set('Đã sao chép đường dẫn SOF để dán vào Add File trong Quartus.')

    def open_programmer(self):
        if self.busy or not self.campaign or self.campaign.state != 'WAITING_FOR_PROGRAMMING':
            return
        self.confirmed.set(False)
        self.status.set('USB đã khởi tạo và đang mở. Tự nạp SOF trong Quartus; Save Messages và Save As CDF mới, rồi chọn hai tệp.')
        self.open_path(PROGRAMMER)

    def initialize_usb(self):
        if self.busy:
            return
        self.confirmed.set(False)
        self.busy = True
        for widget, _ in self.controls:
            widget.configure(state='disabled')
        self.update_ready()
        folder = OUTPUT_ROOT/('ft232h_8mac_startup_'+datetime.now().strftime('%Y%m%d_%H%M%S_%f'))
        self.status.set('Kiểm tra SOF, nguồn, gói V2 và STA; sau đó khởi tạo FT232H và xóa hàng đợi đúng một lần trước SOF…')
        threading.Thread(target=self.hardware_worker, args=('initialize', folder, None, None, False), daemon=False).start()

    def accept_programming(self):
        if self.busy:
            return
        log, cdf, confirmed = self.log_path.get(), self.cdf_path.get(), self.confirmed.get()
        self.busy = True
        for widget, _ in self.controls:
            widget.configure(state='disabled')
        self.update_ready()
        threading.Thread(target=self.hardware_worker, args=('accept', None, log, cdf, confirmed), daemon=False).start()

    def hardware_worker(self, action, folder, log, cdf, confirmed):
        try:
            if action == 'initialize':
                self.campaign = backend_module().ManualCampaign()
                self.campaign.initialize(folder)
                message = 'USB sẵn sàng và được giữ mở. Bấm 2. Mở Programmer, tự nạp SOF 019200BE và lưu Messages/CDF mới.'
            else:
                self.campaign.accept_programming(log, cdf, confirmed=confirmed)
                message = 'Đã kiểm tra Messages/CDF. Sẵn sàng chạy kiểm chứng đầy đủ, sau đó chọn Nhanh và chạy lại trên cùng phiên USB.'
            self.events.put(('hardware_done', message))
        except Exception as error:
            self.events.put(('hardware_error', (str(error), traceback.format_exc())))

    def close_usb(self):
        if self.busy:
            return
        if self.campaign:
            try:
                self.campaign.close()
            except Exception as error:
                messagebox.showerror('Không đóng được phiên', str(error), parent=self.root)
                return
        self.confirmed.set(False)
        self.set_hardware_collapsed(False)
        self.status.set('Đã đóng USB. Sau lỗi: rút USB cả hai bo ít nhất 5 giây, cắm lại → bước 1 → nạp SOF lại. Không tự thử lại job lỗi.')
        self.update_ready()

    def choose_cdf(self):
        value = filedialog.askopenfilename(parent=self.root, title='Chain CDF vừa Save As trong Quartus',
            initialdir=str(Path(self.log_path.get()).parent) if self.log_path.get() else str(ROOT/'output'),
            filetypes=[('Quartus chain', '*.cdf')])
        if value:
            self.cdf_path.set(value)

    def choose_log(self):
        value = filedialog.askopenfilename(parent=self.root, title='Messages của lượt vừa nạp; CDF cùng tên đặt cạnh log',
            initialdir=str(ROOT/'output'), filetypes=[('Messages', '*.txt *.log *.csv'), ('Tất cả', '*.*')])
        if value:
            self.log_path.set(value)
            candidate = Path(value).with_suffix('.cdf')
            if candidate.is_file():
                self.cdf_path.set(str(candidate))

    def log_changed(self, *_):
        self.confirmed.set(False)
        self.update_ready()

    def update_ready(self):
        text_ready = bool(self.text.get('1.0', 'end-1c').strip())
        state = self.campaign.state if self.campaign else 'NEW'
        ready = not self.busy and text_ready and state == 'READY'
        self.run_button.configure(state='normal' if ready else 'disabled')
        self.cpu_button.configure(state='normal' if not self.busy and text_ready else 'disabled')
        self.init_button.configure(state='normal' if not self.busy and state in ('NEW', 'CLOSED') else 'disabled')
        self.close_usb_button.configure(state='normal' if not self.busy and state not in ('NEW', 'CLOSED') else 'disabled')
        self.compact_close_button.configure(state='normal' if not self.busy and state not in ('NEW', 'CLOSED') else 'disabled')
        labels = {'READY': 'USB sẵn sàng', 'FAULT': 'USB đang giữ sau lỗi',
                  'WAITING_FOR_PROGRAMMING': 'Chờ nạp và xác nhận SOF',
                  'INITIALIZING': 'Đang khởi tạo USB', 'CLOSED': 'USB đã đóng', 'NEW': 'USB chưa khởi tạo'}
        self.compact_status.set('SOF 019200BE · ' + labels.get(state, state))
        self.hardware_button.configure(state='normal' if not self.busy and state == 'WAITING_FOR_PROGRAMMING' else 'disabled')
        can_accept = (not self.busy and state == 'WAITING_FOR_PROGRAMMING' and self.confirmed.get()
            and Path(self.log_path.get()).is_file() and Path(self.cdf_path.get()).is_file())
        self.accept_button.configure(state='normal' if can_accept else 'disabled')
        self.update_history_actions()

    def update_estimate(self):
        counts = dict(single=1, policies=4, pruning=5, transport=2, validation=2, all=40)
        try:
            repeats = int(self.repeats.get())
            count = counts[PLAN_CHOICES[self.plan.get()]]*repeats
            self.estimate.set(f'{count} câu trên FPGA = {count*144:,} AV; '
                f'{repeats if self.include_cpu.get() else 0} lượt CPU đối chứng. Mỗi cấu hình dùng cùng SOF; không nạp lại giữa các policy.')
        except (ValueError, KeyError):
            self.estimate.set('Chọn bài chạy và số lượt lặp hợp lệ.')

    def selections(self):
        return dict(kind=PLAN_CHOICES[self.plan.get()], prune_percent=int(self.level.get()[1:]),
                    policy=POLICIES.index(self.policy.get()), transport=TRANSPORTS[self.transport.get()],
                    validation=VALIDATIONS[self.validation.get()], repeats=int(self.repeats.get()))

    def start(self, cpu_only=False):
        if self.busy:
            return
        text = self.text.get('1.0', 'end-1c')
        if not text.strip():
            return
        if not cpu_only and (not self.campaign or self.campaign.state != 'READY'):
            messagebox.showinfo('Chưa xác nhận nạp', 'Khởi tạo USB trước SOF; tự nạp SOF rồi kiểm tra Messages/CDF.', parent=self.root)
            return
        try:
            selection = self.selections()
            if not 1 <= selection['repeats'] <= 10:
                raise ValueError('Số lượt lặp từ 1 đến 10')
        except (ValueError, KeyError) as error:
            messagebox.showerror('Lựa chọn không hợp lệ', str(error), parent=self.root)
            return
        self.busy = True
        self.cancel_event.clear()
        self.answer.set('Đang chuẩn bị đối chứng CPU…' if cpu_only else 'Đang kiểm tra cấu hình và minh chứng nạp…')
        self.status.set('Giữ nguyên phiên USB đã mở trước khi nạp SOF. Nạp model và tạo báo cáo nằm ngoài thời gian toàn câu.')
        self.bar['value'] = 0
        for widget, _ in self.controls:
            widget.configure(state='disabled')
        self.text.configure(state='disabled')
        self.update_ready()
        self.stop_button.configure(state='normal')
        stamp = datetime.now().strftime('%Y%m%d_%H%M%S_%f')
        self.last_output = OUTPUT_ROOT/('ft232h_8mac_'+stamp)
        self.append('\nLượt mới: '+str(self.last_output))
        # Capture all Tk state here; the worker never reads Tk variables.
        args = (self.log_path.get(), text, self.last_output, selection, bool(self.include_cpu.get()), cpu_only)
        threading.Thread(target=self.worker, args=args, daemon=False).start()

    def worker(self, log, text, output, selection, include_cpu, cpu_only):
        try:
            backend = backend_module()
            def progress(event):
                if event.get('stage') == 'result':
                    event = dict(event, result=history_row(event['result'], text=text, output_dir=output))
                self.events.put(('progress', event))
            if cpu_only:
                report = backend.run_cpu_only(text, output, repeats=selection['repeats'],
                    onprogress=progress, cancel_event=self.cancel_event)
            else:
                plan = backend.build_plan(**selection)
                report = self.campaign.run_suite(text, output, plan, include_fp32=include_cpu,
                    onprogress=progress, cancel_event=self.cancel_event)
            self.events.put(('done', report))
        except Exception as error:
            self.events.put(('error', (str(error), traceback.format_exc())))

    def add_result(self, row, *, persist=True, restored=False):
        row = history_row(row)
        meta = row['_gui_history']
        if meta['key'] in self.result_keys:
            return
        saved = True
        if persist:
            try:
                if self.history_store is None:
                    self.history_store = ResultHistory(self.history_path)
                added = self.history_store.add(row)
                if not added and self.history_store.is_deleted(meta['key']):
                    return
            except Exception as error:
                saved = False
                self.append('Chưa lưu được lịch sử: ' + str(error) + '. Kết quả vẫn giữ trong bảng và báo cáo gốc.')
        self.result_keys.add(meta['key'])
        self.rows.append(row)
        cpu = row['kind'] == 'CPU_FP32'
        spec = row.get('spec', {})
        ms = row.get('FPGA_milliseconds', {})
        label = 'FP32 CPU' if cpu else f"V{spec['prune_percent']}"
        values = ('CPU FP32' if cpu else '8 MAC', label, '—' if cpu else POLICIES[spec['policy']], '—' if cpu else ('Tuần tự' if spec['transport'] == 'serial' else 'Nạp chồng'),
            '—' if cpu else ('Đầy đủ' if spec['validation'] == 'full' else 'Nhanh'), row.get('repeat', spec.get('repeat')),
            row['classification'], f"{max(row['probabilities'])*100:.3f}",
            f"{ms['kernel_cycles']:.3f}" if not cpu else '—', f"{ms['compute_cycles']:.3f}" if not cpu else '—',
            f"{row['wall_seconds']:.4f}", '—' if cpu else ('0 sai khác' if row['golden_checked'] else 'Chưa golden'),
            meta['completed_at'].replace('T', ' ')[:19], ' '.join(meta.get('text', '').split()))
        iid = str(len(self.rows)-1)
        self.table.insert('', 'end', iid=iid, values=values)
        self.table.see(iid)
        self.answer.set(f"{label} | {row['classification']} | {max(row['probabilities'])*100:.3f}% | {row['wall_seconds']:.4f} s")
        if not restored:
            self.append('Kết quả: '+' | '.join(str(x) for x in values))
        if not cpu and not restored:
            self.append('Mode thực chạy: '+str(row['actual_mode_counts']))
        if meta.get('output_dir'):
            self.last_output = Path(meta['output_dir'])
        self.update_history_status()
        if not saved:
            self.history_status.set(f'{len(self.rows)} kết quả trong bảng · Có lỗi lưu lịch sử; xem Chi tiết.')
        if not restored:
            self.draw_chart()

    def show_selected(self, _=None):
        self.update_history_actions()
        chosen = self.table.selection()
        if chosen:
            import json
            self.append(json.dumps(self.rows[int(chosen[0])], ensure_ascii=False, indent=2))

    def draw_chart(self):
        self.canvas.delete('all')
        width, height = self.canvas.winfo_width(), self.canvas.winfo_height()
        if width < 100 or height < 70:
            return
        data = []
        for i, row in enumerate(self.rows[-40:]):
            if self.metric.get() == 'Toàn câu (s)':
                value = row['wall_seconds']
            elif row['kind'] == 'CPU_FP32':
                continue
            else:
                value = row['FPGA_milliseconds']['kernel_cycles' if self.metric.get() == 'Kernel (ms)' else 'compute_cycles']
            s = row.get('spec')
            label = 'CPU' if s is None else f"V{s['prune_percent']}\n{POLICIES[s['policy']]}\n{'S' if s['transport']=='serial' else 'Q'} {s['validation'][0]}"
            data.append((label, value, '#798da4' if s is None else ('#156c88', '#cb871e', '#7553b3', '#218364')[s['policy']]))
        if not data:
            self.canvas.create_text(width/2, height/2, text='Chưa có số liệu cho đại lượng đã chọn.', fill='#6c7f90')
            return
        top, bottom, left = 25, max(40, height-62), 60
        max_value = max(x[1] for x in data) or 1
        for tick in range(5):
            value = max_value*tick/4
            y = bottom-(bottom-top)*tick/4
            self.canvas.create_line(left, y, width-15, y, fill='#e5edf3')
            self.canvas.create_text(left-5, y, text=f'{value:.3g}', anchor='e', fill='#476277')
        step = (width-left-15)/len(data)
        for i, (label, value, color) in enumerate(data):
            x0 = left+i*step+step*.15
            y = bottom-(bottom-top)*value/max_value
            self.canvas.create_rectangle(x0, y, x0+step*.7, bottom, fill=color, outline='')
            if len(data) <= 12:
                self.canvas.create_text(x0+step*.35, y-8, text=f'{value:.3g}', fill='#24465a', font=('Segoe UI', 9))
            self.canvas.create_text(x0+step*.35, bottom+5, text=label if len(data)<=16 else str(i+1), anchor='n', font=('Segoe UI', 8))

    def stop(self):
        self.cancel_event.set()
        self.stop_button.configure(state='disabled')
        self.status.set('Đã yêu cầu dừng sau câu hiện tại; chờ nhận đủ phản hồi, giữ USB mở cho lượt tiếp theo.')

    def poll(self):
        try:
            while True:
                kind, value = self.events.get_nowait()
                if kind == 'hardware_done':
                    self.set_hardware_collapsed(bool(self.campaign and self.campaign.state == 'READY'))
                    self.status.set(value)
                    self.append(value)
                    self.finish()
                elif kind == 'hardware_error':
                    message, detail = value
                    self.status.set('Chưa sẵn sàng: '+message)
                    self.append(message+'\n'+detail)
                    self.finish()
                elif kind == 'progress':
                    if value.get('stage') == 'result':
                        self.add_result(value['result'])
                    else:
                        self.status.set(value.get('message', 'Đang chạy…'))
                        if 'jobs_completed' in value:
                            self.bar['value'] = value['jobs_completed']
                elif kind == 'done':
                    self.status.set(f"{value['status']} · {value['completed_FPGA_cases']}/{value['planned_FPGA_cases']} câu FPGA; "
                                    f"{value['completed_CPU_references']} đối chứng CPU. Đã lưu JSON, CSV và HTML.")
                    self.append('Kết thúc: '+value['status'])
                    self.finish()
                else:
                    message, detail = value
                    self.answer.set('CHƯA HOÀN THÀNH — không tính PASS')
                    self.status.set('Dừng do lỗi, USB giữ mở; không thử lại. Xem LED/minh chứng; Đóng phiên USB → khởi động nguội hai bo → khởi tạo USB → nạp SOF lại.')
                    self.append(message+'\n'+detail)
                    self.finish()
        except queue.Empty:
            pass
        self.root.after(100, self.poll)

    def finish(self):
        self.busy = False
        for widget, state in self.controls:
            widget.configure(state=state)
        self.text.configure(state='normal')
        self.stop_button.configure(state='disabled')
        self.confirmed.set(bool(self.campaign and self.campaign.state == 'READY'))
        self.update_ready()

    def open_results(self):
        selected = self.table.selection()
        folder = self.last_output
        if selected:
            source = self.rows[int(selected[0])].get('_gui_history', {}).get('output_dir')
            if source:
                folder = Path(source)
        if folder and folder.is_dir():
            self.open_path(folder)
        else:
            self.status.set('Chưa có thư mục kết quả của lượt chạy này.')

    def close(self):
        if self.busy:
            messagebox.showinfo('Đang chạy', 'Bấm Dừng sau câu hiện tại và chờ kết thúc trước khi đóng.', parent=self.root)
        else:
            if self.campaign:
                self.campaign.close()
            self.root.destroy()


if __name__ == '__main__':
    root = tk.Tk()
    UnifiedDemo(root)
    root.mainloop()
