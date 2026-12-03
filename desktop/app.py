#!/usr/bin/env python3
"""Run with python -m desktop.app, or use the packaged macOS .app."""
from pathlib import Path
import argparse
import json
import os
import queue
import shutil
import subprocess
import sys
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk
import wave

# Also support PyInstaller's script entry point.
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from desktop.audio import Player
from desktop.clone_preprocess import preprocess_wav_inplace
from desktop.recorder import record_wav
from desktop.models import ALT_MANIFEST_SHA256, APP_VERSION, available_packages, LOCAL_ONLY_PACKAGES, P3_ONLY_PACKAGES, P5_ONLY_PACKAGES, PACKAGES, package_subdir, VOICE_NAMES
from desktop.engine import supports_four_round
from desktop.worker import Worker
from desktop.download import CHANNELS
from desktop.theme import PALETTE, brand, configure


def user_directory():
    if sys.platform == "darwin":
        return Path.home() / "Library/Application Support/OrTTS Desktop"
    if sys.platform == "win32":
        return Path(os.environ.get("LOCALAPPDATA", Path.home())) / "OrTTS Desktop"
    return Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "ortts-desktop"


def format_bytes(value):
    for unit in ("B", "KiB", "MiB", "GiB"):
        if value < 1024 or unit == "GiB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024


class App:
    def __init__(self, root, library=None, state_dir=None, stream_player=None):
        self.root = root
        self.home = Path(state_dir or user_directory())
        self.home.mkdir(parents=True, exist_ok=True)
        self.config_path = self.home / "settings.json"
        try:
            config = json.loads(self.config_path.read_text())
            if not isinstance(config, dict):
                config = {}
        except (OSError, ValueError):
            config = {}
        known = config.get("verified_directories", [])
        self.verified_directories = [p for p in known if isinstance(p, str)][:8] if isinstance(known, list) else []
        raw_pkg_dirs = config.get("package_directories", {})
        self.package_directories = {k: v for k, v in raw_pkg_dirs.items() if isinstance(k, str) and isinstance(v, str)} if isinstance(raw_pkg_dirs, dict) else {}
        self.streaming = stream_player is not None
        self.player = stream_player or Player()
        self.worker = Worker(self.home / "outputs", library,
                             pcm_sink=self.player.feed if self.streaming else None)
        self.busy = False
        self.closing = False
        self.pack = None
        self.wav = None
        self.last_audio = None
        self.last_error = None
        self.action = None
        self.cancelling = False
        self.recording = False
        self.download_parent = config.get("download_parent", "")
        self.clone_consent_skip = bool(config.get("clone_consent_skip", False))
        self.transfer = tk.StringVar(value="")
        self.model_status = tk.StringVar(value="尚未加载模型")
        self.lang = config.get("lang", "zh") if config.get("lang") in ("zh", "en") else "zh"
        self.lang_btn_var = tk.StringVar(value="中文" if self.lang == "en" else "EN")
        self.four_round_supported = supports_four_round(library)
        self.packages = available_packages(self.four_round_supported)
        package = config.get("package", "S15")
        package = package if isinstance(package, str) and package in self.packages else "S15"
        family = configure(root)
        root.title(self.tr(f"OrTTS v{APP_VERSION} · 本地语音", f"OrTTS v{APP_VERSION} · Local Speech"))
        root.geometry("1000x820")
        root.minsize(900, 760)
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.speech_panels = []
        self.notebook = ttk.Notebook(root)
        if self.notebook:
            self.notebook.pack(fill="both", expand=True)
        frame = ttk.Frame(self.notebook or root, padding=24)
        self.frame = frame
        if self.notebook:
            self.notebook.add(frame, text=self.tr("OrTTS 合成", "OrTTS"))
            from desktop.speech_panel import SpeechPanel
            for task, title_zh, title_en in (("tts", "其他语音合成", "Other TTS"), ("asr", "语音识别", "ASR")):
                panel = SpeechPanel(self.notebook, task, self.home, library)
                self.speech_panels.append(panel)
                self.notebook.add(panel, text=self.tr(title_zh, title_en))
            self.active_tab = str(frame)
            self.notebook.bind("<<NotebookTabChanged>>", self.change_page)
        else:
            frame.pack(fill="both", expand=True)
        frame.columnconfigure(0, weight=1)
        frame.rowconfigure(2, weight=1)
        header = ttk.Frame(frame)
        header.grid(row=0, column=0, sticky="ew", pady=(0, 18))
        self.icon = brand(root)
        if self.icon:
            ttk.Label(header, image=self.icon).pack(side="left", padx=(0, 14))
        heading = ttk.Frame(header)
        heading.pack(side="left")
        self.title_label = ttk.Label(heading, text=self.tr(f"OrTTS v{APP_VERSION} 语音合成", f"OrTTS v{APP_VERSION} Synthesis"), style="Title.TLabel")
        self.title_label.pack(anchor="w")
        self.subtitle_label = ttk.Label(heading, text=self.tr("输入文字，合成语音。", "Enter text to synthesize offline."), style="Muted.TLabel")
        self.subtitle_label.pack(anchor="w", pady=(3, 0))
        self.lang_button = ttk.Button(header, textvariable=self.lang_btn_var, width=6, command=self.toggle_language)
        self.lang_button.pack(side="right")
        model = ttk.Frame(frame, padding=18, style="Card.TFrame")
        model.grid(row=1, column=0, sticky="ew", pady=(0, 14))
        model.columnconfigure(1, weight=1)
        self.model_sec_label = ttk.Label(model, text=self.tr("模型与音色", "Model & Voice"), style="Section.TLabel")
        self.model_sec_label.grid(row=0, column=0, sticky="w", pady=(0, 12))
        ttk.Label(model, textvariable=self.model_status, style="CardMuted.TLabel").grid(row=0, column=1, columnspan=3, sticky="e", pady=(0, 12))
        self.pkg_label = ttk.Label(model, text=self.tr("模型版本", "Model Tier"), style="Card.TLabel")
        self.pkg_label.grid(row=1, column=0, sticky="w", padx=(0, 12))
        self.package = tk.StringVar(value=self.packages[package][0])
        self.package_box = ttk.Combobox(model, textvariable=self.package, values=[p[0] for p in self.packages.values()], state="readonly")
        self.package_box.grid(row=1, column=1, columnspan=3, sticky="ew")
        self.package_box.bind("<<ComboboxSelected>>", self.invalidate)
        self.dir_label = ttk.Label(model, text=self.tr("本地目录", "Local Folder"), style="Card.TLabel")
        self.dir_label.grid(row=2, column=0, sticky="w", pady=10)
        self.directory = tk.StringVar(value=config.get("directory", ""))
        self.directory_entry = ttk.Entry(model, textvariable=self.directory, state="readonly")
        self.directory_entry.grid(row=2, column=1, sticky="ew", padx=(0, 8))
        self.import_button = ttk.Button(model, text=self.tr("导入本地模型…", "Import Folder…"), command=self.choose_directory)
        self.import_button.grid(row=2, column=2, padx=(0, 8))
        self.revalidate_button = ttk.Button(model, text=self.tr("校验此目录", "Verify"), command=lambda: self.import_directory(self.directory.get()))
        self.revalidate_button.grid(row=2, column=3)
        self.dl_label = ttk.Label(model, text=self.tr("在线获取", "Download"), style="Card.TLabel")
        self.dl_label.grid(row=3, column=0, sticky="w")
        downloads = ttk.Frame(model, style="CardInner.TFrame")
        downloads.grid(row=3, column=1, columnspan=3, sticky="ew")
        saved_channel = config.get("channel", "ModelScope")
        self.channel = tk.StringVar(value=saved_channel if isinstance(saved_channel, str) and saved_channel in CHANNELS else "ModelScope")
        self.channel_box = ttk.Combobox(downloads, textvariable=self.channel, values=list(CHANNELS), width=16, state="readonly")
        self.channel_box.pack(side="left", padx=(0, 8))
        self.download_button = ttk.Button(downloads, text=self.tr("下载 / 继续…", "Download / Resume…"), command=self.download)
        self.download_button.pack(side="left")
        options = ttk.Frame(model, style="CardInner.TFrame")
        options.grid(row=4, column=0, columnspan=4, sticky="ew", pady=(14, 0))
        self.variant_label = ttk.Label(options, text=self.tr("推理版本", "Variant"), style="Card.TLabel")
        self.variant_label.pack(side="left")
        self.variant = tk.StringVar(value="P5" if package in P5_ONLY_PACKAGES else "P3")
        self.variant_box = ttk.Combobox(options, textvariable=self.variant, values=["P5"] if package in P5_ONLY_PACKAGES else ["P3"] if package in P3_ONLY_PACKAGES else ["P3", "P5"], width=7, state="readonly")
        self.variant_box.pack(side="left", padx=(8, 20))
        self.voice_label = ttk.Label(options, text=self.tr("音色", "Voice"), style="Card.TLabel")
        self.voice_label.pack(side="left")
        self.voice = tk.StringVar(value="")
        self.voice_box = ttk.Combobox(options, textvariable=self.voice, values=[], width=9, state="disabled")
        self.voice_box.pack(side="left", padx=(8, 20))
        self.threads_label = ttk.Label(options, text=self.tr("CPU 线程", "CPU Threads"), style="Card.TLabel")
        self.threads_label.pack(side="left")
        self.threads = tk.StringVar(value="4")
        self.thread_box = ttk.Combobox(options, textvariable=self.threads, values=list(map(str, range(1, 9))), width=4, state="readonly")
        self.thread_box.pack(side="left", padx=8)
        self.release_button = ttk.Button(options, text=self.tr("释放模型", "Unload Model"), command=self.release)
        self.release_button.pack(side="right")
        clone_row = ttk.Frame(model, style="CardInner.TFrame")
        clone_row.grid(row=5, column=0, columnspan=4, sticky="ew", pady=(10, 0))
        self.clone_label = ttk.Label(clone_row, text=self.tr("音色克隆", "Voice Clone"), style="Card.TLabel")
        self.clone_label.pack(side="left", padx=(0, 10))
        self.import_clone_button = ttk.Button(clone_row, text=self.tr("导入参考音频克隆…", "Import Audio to Clone…"), command=self.import_clone_audio)
        self.import_clone_button.pack(side="left", padx=(0, 8))
        self.record_clone_button = ttk.Button(clone_row, text=self.tr("录音 6 秒克隆", "Record 6s to Clone"), command=self.record_clone_audio)
        self.record_clone_button.pack(side="left", padx=(0, 8))
        self.export_voice_button = ttk.Button(clone_row, text=self.tr("导出音色 .f32…", "Export .f32…"), command=self.export_cloned_voice)
        self.export_voice_button.pack(side="left")
        editor = ttk.Frame(frame, padding=18, style="Card.TFrame")
        editor.grid(row=2, column=0, sticky="nsew")
        editor.columnconfigure(0, weight=1)
        editor.rowconfigure(1, weight=1)
        title = ttk.Frame(editor, style="CardInner.TFrame")
        title.grid(row=0, column=0, sticky="ew", pady=(0, 10))
        self.input_title_label = ttk.Label(title, text=self.tr("合成文本", "Input Text"), style="Section.TLabel")
        self.input_title_label.pack(side="left")
        self.text_count = tk.StringVar(value="")
        ttk.Label(title, textvariable=self.text_count, style="CardMuted.TLabel").pack(side="right")
        text_frame = ttk.Frame(editor, style="CardInner.TFrame")
        text_frame.grid(row=1, column=0, sticky="nsew")
        self.text = tk.Text(text_frame, wrap="word", font=(family, 13), padx=12, pady=12, height=5, undo=True,
                            relief="flat", highlightthickness=1, highlightbackground=PALETTE["border"],
                            highlightcolor=PALETTE["accent"], background=PALETTE["card"],
                            foreground=PALETTE["text"], insertbackground=PALETTE["accent"])
        scrollbar = ttk.Scrollbar(text_frame, command=self.text.yview)
        scrollbar.pack(side="right", fill="y")
        self.text.configure(yscrollcommand=scrollbar.set)
        self.text.pack(fill="both", expand=True)
        self.text.insert("1.0", self.tr("你好，欢迎使用 OrTTS 本地语音合成。", "Hello, welcome to OrTTS local speech synthesis."))
        self.text.bind("<<Modified>>", self.update_text_count)
        self.update_text_count()
        self.editor_hint_label = ttk.Label(editor, text=self.tr("支持中文和英文", "Supports Chinese & English"), style="CardMuted.TLabel")
        self.editor_hint_label.grid(row=2, column=0, sticky="w", pady=(8, 0))
        buttons = ttk.Frame(frame)
        buttons.grid(row=3, column=0, sticky="ew", pady=14)
        self.synth_button = ttk.Button(buttons, text=self.tr("合成语音", "Synthesize"), style="Primary.TButton", command=self.synthesize)
        self.synth_button.pack(side="left")
        self.play_button = ttk.Button(buttons, text=self.tr("重播", "Replay"), command=self.play)
        self.play_button.pack(side="left", padx=8)
        self.save_button = ttk.Button(buttons, text=self.tr("保存 WAV…", "Save WAV…"), command=self.save)
        self.save_button.pack(side="left")
        self.stop_button = ttk.Button(buttons, text=self.tr("停止", "Stop"), command=self.stop)
        self.stop_button.pack(side="left", padx=8)
        self.autoplay = tk.BooleanVar(value=True)
        self.autoplay_button = ttk.Checkbutton(buttons, text=self.tr("边合成边播放", "Stream playback") if self.streaming else self.tr("合成后自动播放", "Auto-play"), variable=self.autoplay)
        self.autoplay_button.pack(side="right")
        self.status = tk.StringVar(value=self.tr("导入已有模型，或选择通道下载模型，即可开始。", "Import a local folder or download a model to start."))
        self.status_label = ttk.Label(frame, textvariable=self.status, wraplength=900)
        self.status_label.grid(row=4, column=0, sticky="w")
        self.progress = ttk.Progressbar(frame, mode="determinate", value=0, maximum=100)
        self.progress.grid(row=5, column=0, sticky="ew", pady=(8, 6))
        self.transfer_label = ttk.Label(frame, textvariable=self.transfer, style="Muted.TLabel", wraplength=900)
        self.transfer_label.grid(row=6, column=0, sticky="w")
        root.bind("<Configure>", lambda event: self.resize(event), add=True)
        self._buttons()
        root.after(80, self.poll)

    def tr(self, zh, en):
        return en if getattr(self, "lang", "zh") == "en" else zh

    def toggle_language(self):
        if self.busy or self.closing:
            return
        self.lang = "en" if self.lang == "zh" else "zh"
        self.lang_btn_var.set("中文" if self.lang == "en" else "EN")
        self.root.title(self.tr(f"OrTTS v{APP_VERSION} · 本地语音", f"OrTTS v{APP_VERSION} · Local Speech"))
        self.title_label.configure(text=self.tr(f"OrTTS v{APP_VERSION} 语音合成", f"OrTTS v{APP_VERSION} Synthesis"))
        self.subtitle_label.configure(text=self.tr("输入文字，合成语音。", "Enter text to synthesize offline."))
        self.model_sec_label.configure(text=self.tr("模型与音色", "Model & Voice"))
        self.pkg_label.configure(text=self.tr("模型版本", "Model Tier"))
        self.dir_label.configure(text=self.tr("本地目录", "Local Folder"))
        self.import_button.configure(text=self.tr("导入本地模型…", "Import Folder…"))
        self.revalidate_button.configure(text=self.tr("校验此目录", "Verify"))
        self.dl_label.configure(text=self.tr("在线获取", "Download"))
        self.download_button.configure(text=self.tr("下载 / 继续…", "Download / Resume…"))
        self.variant_label.configure(text=self.tr("推理版本", "Variant"))
        self.voice_label.configure(text=self.tr("音色", "Voice"))
        self.threads_label.configure(text=self.tr("CPU 线程", "CPU Threads"))
        self.release_button.configure(text=self.tr("释放模型", "Unload Model"))
        self.clone_label.configure(text=self.tr("音色克隆", "Voice Clone"))
        self.import_clone_button.configure(text=self.tr("导入参考音频克隆…", "Import Audio to Clone…"))
        self.record_clone_button.configure(text=self.tr("录音 6 秒克隆", "Record 6s to Clone"))
        self.export_voice_button.configure(text=self.tr("导出音色 .f32…", "Export .f32…"))
        self._refresh_voice_choices()
        self.input_title_label.configure(text=self.tr("合成文本", "Input Text"))
        self.editor_hint_label.configure(text=self.tr("支持中文和英文", "Supports Chinese & English"))
        self.synth_button.configure(text=self.tr("合成语音", "Synthesize"))
        self.play_button.configure(text=self.tr("重播", "Replay"))
        self.save_button.configure(text=self.tr("保存 WAV…", "Save WAV…"))
        self.autoplay_button.configure(text=self.tr("边合成边播放", "Stream playback") if self.streaming else self.tr("合成后自动播放", "Auto-play"))
        if self.notebook:
            self.notebook.tab(self.frame, text=self.tr("OrTTS 合成", "OrTTS"))
            for panel, zh_t, en_t in zip(self.speech_panels, ("其他语音合成", "语音识别"), ("Other TTS", "ASR")):
                self.notebook.tab(panel, text=self.tr(zh_t, en_t))
        self.save_settings()

    def package_key(self):
        return next(k for k, v in self.packages.items() if v[0] == self.package.get())

    def change_page(self, event=None):
        selected = self.notebook.select()
        if selected == self.active_tab:
            return
        if self.busy or any(panel.busy for panel in self.speech_panels):
            self.notebook.select(self.active_tab)
            return
        self.player.stop()
        for panel in self.speech_panels:
            panel.player.stop()
        self.active_tab = selected

    def resize(self, event):
        if event.widget is self.root:
            width = max(600, event.width - 50)
            self.status_label.configure(wraplength=width)
            self.transfer_label.configure(wraplength=width)

    def update_text_count(self, event=None):
        count = len(self.text.get("1.0", "end").strip())
        self.text_count.set(f"{count} / 2000 字")
        self.text.edit_modified(False)

    def save_settings(self):
        try:
            self.config_path.write_text(json.dumps({"directory": self.directory.get(), "package": self.package_key(),
                                                   "channel": self.channel.get(), "download_parent": self.download_parent,
                                                   "lang": self.lang,
                                                   "clone_consent_skip": self.clone_consent_skip,
                                                   "verified_directories": self.verified_directories,
                                                   "package_directories": self.package_directories}, ensure_ascii=False))
        except OSError:
            self.transfer.set("设置未能保存；本次操作不受影响，下次启动需重新选择目录。")

    def _buttons(self):
        editable = not self.busy and not self.closing and not self.recording
        for widget in (self.package_box, self.variant_box, self.thread_box):
            widget.configure(state="readonly" if editable else "disabled")
        self.voice_box.configure(state="readonly" if editable and self.pack else "disabled")
        self.import_button.configure(state="normal" if editable else "disabled")
        self.synth_button.configure(state="normal" if editable and self.pack else "disabled")
        for widget in (self.play_button, self.save_button):
            widget.configure(state="normal" if self.wav and editable else "disabled")
        self.stop_button.configure(state="normal" if not self.closing and not self.cancelling and (self.busy or self.player.process) else "disabled",
                                   text="取消下载" if self.action == "download" else "取消校验" if self.action == "import" else "停止")
        self.release_button.configure(state="normal" if editable and self.pack else "disabled")
        self.import_clone_button.configure(state="normal" if editable and self.pack else "disabled")
        self.record_clone_button.configure(state="normal" if editable and self.pack else "disabled")
        self.export_voice_button.configure(state="normal" if editable and self.custom_voice_path() is not None else "disabled")
        local_only = self.package_key() in LOCAL_ONLY_PACKAGES
        self.download_button.configure(state="normal" if editable and not local_only else "disabled")
        self.channel_box.configure(state="readonly" if editable and not local_only else "disabled")
        self.revalidate_button.configure(state="normal" if editable and self.directory.get() else "disabled")
        self.autoplay_button.configure(state="normal" if editable else "disabled")

    def custom_voice_path(self):
        custom_dir = self.home / "custom_voices"
        preferred = custom_dir / "cloned-1024.f32"
        if preferred.is_file() and preferred.stat().st_size in (1024 * 4, 2048 * 4):
            return preferred
        for p in sorted(custom_dir.glob("cloned-*.f32")):
            if p.is_file() and p.stat().st_size in (1024 * 4, 2048 * 4):
                return p
        return None

    def _voice_label(self, key):
        if key == "__cloned__":
            return self.tr("克隆音色", "Cloned Voice")
        en_map = {"female": "Female 1", "female_2": "Female 2", "male": "Male 1", "male_2": "Male 2"}
        return en_map.get(key, key) if self.lang == "en" else VOICE_NAMES.get(key, key)

    def _voice_labels(self):
        if not self.pack:
            return []
        labels = [self._voice_label(v) for v in self.pack.voices]
        if self.custom_voice_path() is not None:
            labels.append(self._voice_label("__cloned__"))
        return labels

    def _refresh_voice_choices(self, select_cloned=False):
        if not self.pack:
            return
        prev = self.voice.get()
        was_cloned = prev in ("克隆音色", "Cloned Voice")
        labels = self._voice_labels()
        self.voice_box.configure(values=labels)
        if select_cloned or (was_cloned and self.custom_voice_path() is not None):
            self.voice.set(self._voice_label("__cloned__"))
        elif prev in labels:
            self.voice.set(prev)
        elif prev in VOICE_NAMES.values():
            rev = {v: k for k, v in VOICE_NAMES.items()}
            self.voice.set(self._voice_label(rev[prev]))
        elif prev in ("Female 1", "Female 2", "Male 1", "Male 2"):
            rev = {"Female 1": "female", "Female 2": "female_2", "Male 1": "male", "Male 2": "male_2"}
            self.voice.set(self._voice_label(rev[prev]))
        elif labels:
            self.voice.set(labels[0])

    def _confirm_clone_consent(self):
        if self.clone_consent_skip:
            return True
        accepted = {"ok": False}
        win = tk.Toplevel(self.root)
        win.title(self.tr("音色克隆合规与授权声明", "Voice Cloning Compliance Notice"))
        win.transient(self.root)
        win.resizable(False, False)
        body = ttk.Frame(win, padding=20)
        body.pack(fill="both", expand=True)
        notice = self.tr(
            "使用音色克隆功能前，请仔细阅读并遵守以下合规要求：\n\n"
            "1. 严禁将合成声音用于电信网络诈骗、冒充他人身份、恶意欺诈、诽谤造谣、虚假信息传播或任何违法违规用途；\n"
            "2. 仅可使用您本人声音，或在事先取得声音权利人明确合法授权的情况下克隆他人音色；\n"
            "3. 生成与传播音频时应依法做好显著标识并承担相应法律责任。",
            "Before using Voice Cloning, please read and agree to these requirements:\n\n"
            "1. Do NOT use cloned voices for fraud, impersonation, misinformation, defamation, or any unlawful purpose;\n"
            "2. Only clone your own voice or a voice for which you have obtained explicit prior consent from the speaker;\n"
            "3. Label synthetic audio responsibly in accordance with applicable laws and regulations."
        )
        ttk.Label(body, text=notice, wraplength=440, justify="left").pack(anchor="w")
        skip_var = tk.BooleanVar(value=False)
        ttk.Checkbutton(
            body,
            text=self.tr("我承诺合法合规使用并已获授权，下次不再提醒", "I promise lawful & authorized use; don't show again"),
            variable=skip_var,
        ).pack(anchor="w", pady=(14, 12))
        btn_row = ttk.Frame(body)
        btn_row.pack(fill="x")
        def on_agree():
            accepted["ok"] = True
            if skip_var.get():
                self.clone_consent_skip = True
                self.save_settings()
            win.destroy()
        ttk.Button(btn_row, text=self.tr("取消", "Cancel"), command=win.destroy).pack(side="right", padx=(8, 0))
        ttk.Button(btn_row, text=self.tr("我承诺并继续", "Agree & Continue"), style="Primary.TButton", command=on_agree).pack(side="right")
        win.grab_set()
        self.root.wait_window(win)
        return accepted["ok"]

    def _prepare_clone_wav(self, src_path):
        src = Path(src_path)
        if src.suffix.lower() == ".wav":
            try:
                with wave.open(str(src), "rb") as wf:
                    if wf.getnchannels() in (1, 2) and wf.getsampwidth() in (2, 4) and 8000 <= wf.getframerate() <= 192000:
                        return str(src), None
            except wave.Error:
                pass
        custom_dir = self.home / "custom_voices"
        custom_dir.mkdir(parents=True, exist_ok=True)
        tmp_wav = custom_dir / "_ref_tmp.wav"
        tmp_wav.unlink(missing_ok=True)
        converters = []
        if shutil.which("/usr/bin/afconvert"):
            converters.append(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@24000", "-c", "1", str(src), str(tmp_wav)])
        if shutil.which("ffmpeg"):
            converters.append(["ffmpeg", "-y", "-i", str(src), "-ac", "1", "-ar", "24000", "-sample_fmt", "s16", str(tmp_wav)])
        for cmd in converters:
            proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if proc.returncode == 0 and tmp_wav.is_file() and tmp_wav.stat().st_size > 44:
                return str(tmp_wav), tmp_wav
        raise RuntimeError(self.tr("无法解码参考音频，请提供标准 WAV（或安装 ffmpeg）。", "Cannot decode reference audio; please use standard WAV or install ffmpeg."))

    def import_clone_audio(self):
        if self.busy or self.closing or self.recording or not self.pack:
            return
        if not self._confirm_clone_consent():
            return
        path = filedialog.askopenfilename(
            title=self.tr("选择参考音频（建议 3~10 秒清晰人声）", "Select Reference Audio (3-10s clear speech recommended)"),
            filetypes=[(self.tr("音频文件", "Audio Files"), "*.wav *.mp3 *.m4a *.flac *.aac *.caf *.aiff"), (self.tr("所有文件", "All Files"), "*")],
        )
        if not path:
            return
        try:
            wav_path, cleanup = self._prepare_clone_wav(path)
        except Exception as exc:
            messagebox.showerror(self.tr("音色克隆", "Voice Clone"), str(exc))
            return
        self.player.stop()
        self.status.set(self.tr("正在提取参考音色特征…", "Extracting speaker embedding from reference audio…"))
        self._submit("clone_wav", wav_path=wav_path, cleanup_wav=cleanup, variant=self.variant.get(), threads=int(self.threads.get()), base_voice=self.pack.voices[0])

    def record_clone_audio(self):
        if self.busy or self.closing or self.recording or not self.pack:
            return
        if not self._confirm_clone_consent():
            return
        custom_dir = self.home / "custom_voices"
        custom_dir.mkdir(parents=True, exist_ok=True)
        tmp_wav = custom_dir / "_rec_tmp.wav"
        tmp_wav.unlink(missing_ok=True)
        self.player.stop()
        self.recording = True
        self._buttons()
        self.status.set(self.tr("正在录音 6 秒，请用自然语速朗读…", "Recording 6 seconds, speak naturally…"))
        variant, threads, base_voice = self.variant.get(), int(self.threads.get()), self.pack.voices[0]

        def capture():
            err = None
            try:
                record_wav(tmp_wav, duration_s=6.0)
                preprocess_wav_inplace(tmp_wav)
            except Exception as exc:
                tmp_wav.unlink(missing_ok=True)
                err = str(exc)

            def finish_capture():
                self.recording = False
                if self.closing:
                    tmp_wav.unlink(missing_ok=True)
                    return
                if err:
                    self._buttons()
                    self.status.set(err)
                    messagebox.showerror(self.tr("录音克隆", "Record Clone"), err)
                    return
                self.status.set(self.tr("录音完成，正在提取克隆音色…", "Recording finished, cloning voice…"))
                self._submit("clone_wav", wav_path=str(tmp_wav), cleanup_wav=tmp_wav, variant=variant, threads=threads, base_voice=base_voice)

            self.root.after(0, finish_capture)

        threading.Thread(target=capture, name="ortts-record-clone", daemon=True).start()

    def export_cloned_voice(self):
        src = self.custom_voice_path()
        if self.busy or not src:
            return
        destination = filedialog.asksaveasfilename(
            title=self.tr("导出自定义音色 (.f32)", "Export Custom Voice (.f32)"),
            defaultextension=".f32",
            initialfile="custom_voice.f32",
            filetypes=[("OrTTS Speaker Embedding (*.f32)", "*.f32")],
        )
        if destination:
            try:
                shutil.copyfile(src, destination)
                self.status.set(self.tr(f"已导出自定义音色：{destination}", f"Exported custom voice: {destination}"))
            except OSError as exc:
                self.status.set(self.tr(f"导出失败：{exc}", f"Export failed: {exc}"))

    def download(self):
        if self.busy or self.closing:
            return
        package = self.package_key()
        if package in LOCAL_ONLY_PACKAGES:
            messagebox.showinfo("本地导入模型", f"{PACKAGES[package][0]} 为本地冻结预览包，请使用 repack.py 生成模型目录后通过「导入本地模型…」加载。")
            return
        if self.channel.get() in ("HF Mirror", "Hugging Face") and package not in ALT_MANIFEST_SHA256:
            messagebox.showinfo(
                self.tr("通道暂不支持此历史版本", "Channel Unavailable for Legacy Tier"),
                self.tr(
                    f"{PACKAGES[package][0]} 仅托管于 ModelScope，请先将通道切换为 ModelScope。",
                    f"{PACKAGES[package][0]} is hosted only on ModelScope. Please switch the download channel to ModelScope.",
                ),
            )
            return
        if not messagebox.askyesno("下载模型", f"将通过 {self.channel.get()} 下载 {PACKAGES[package][0]}。\n完整包可能需要数 GB；当前网络是否计费未知。\n已有文件仅校验通过后复用，不覆盖旧文件。\n\n确认继续联网并选择存放目录？"):
            return
        initial = Path(self.download_parent) if isinstance(self.download_parent, str) and self.download_parent else self.home
        parent = filedialog.askdirectory(title="选择模型存放位置（按版本创建子目录）",
                                         initialdir=str(initial if initial.is_dir() else self.home))
        if not parent:
            return
        directory = Path(parent) / package_subdir(package)
        reuse = list(self.verified_directories)
        for p in self.package_directories.values():
            if p not in reuse:
                reuse.append(p)
        legacy_v05 = Path(parent) / "v0.5.0"
        if legacy_v05.is_dir() and str(legacy_v05) not in reuse:
            reuse.append(str(legacy_v05))
        if self.pack and str(self.pack.root) not in reuse:
            reuse.append(str(self.pack.root))
        self.player.stop()
        self.pack = None
        self.voice.set("")
        self.directory.set(str(directory))
        self.download_parent = str(parent)
        self.save_settings()
        self.model_status.set("正在下载 · 完整校验后可用")
        self.status.set("准备下载并校验模型…")
        self._submit("download", directory=directory, package=package,
                     channel=self.channel.get(), reuse_roots=reuse)

    def release(self):
        if self.busy or self.closing:
            return
        self.player.stop()
        self._submit("unload")
        self.status.set("正在释放模型，保留已校验目录…")

    def _submit(self, action, **args):
        self.busy = True
        self.last_error = None
        self.action = action
        self.cancelling = False
        self.status_label.configure(foreground="#243047")
        self.progress.stop()
        self.progress.configure(mode="indeterminate", value=0, maximum=100)
        self.progress.start(12)
        if action in ("download", "import"):
            self.transfer.set("正在验证固定清单与文件；校验通过前不会加载模型。")
        self._buttons()
        self.worker.submit(action, **args)

    def invalidate(self, event=None):
        if self.busy or self.closing:
            return
        package = self.package_key()
        self.pack = None
        self.voice.set("")
        self.voice_box.configure(values=[])
        self.variant.set("P5" if package in P5_ONLY_PACKAGES else "P3")
        self.variant_box.configure(values=["P5"] if package in P5_ONLY_PACKAGES else ["P3"] if package in P3_ONLY_PACKAGES else ["P3", "P5"])
        self.model_status.set("尚未校验此版本")
        saved_dir = self.package_directories.get(package, "")
        if not saved_dir:
            base = Path(self.download_parent) if isinstance(self.download_parent, str) and self.download_parent else self.home
            candidate = base / package_subdir(package)
            if candidate.is_dir():
                saved_dir = str(candidate)
        self.directory.set(saved_dir)
        self._submit("release")
        if package == "Custom":
            self.status.set("已选择自定义/第三方模型，请通过「导入本地模型…」选择含 DOWNLOAD_MANIFEST.json 或 model.json 的目录。")
        elif package in LOCAL_ONLY_PACKAGES:
            self.status.set("已选择冻结四轮 P3 包，请通过「导入本地模型…」选择 repack.py 生成的目录。")
        elif package == "G4" and not self.four_round_supported:
            self.status.set("提示：极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，当前引擎不支持，请升级引擎后再合成。")
        else:
            self.status.set("版本已切换，请下载或选择对应模型目录校验。")

    def choose_directory(self):
        directory = filedialog.askdirectory(title="选择包含清单、native、voices 的完整模型目录", initialdir=self.directory.get() or str(Path.home()))
        if directory:
            self.import_directory(directory)

    def import_directory(self, directory):
        if self.busy or self.closing or not directory:
            return
        self.player.stop()
        self.pack = None
        self.voice.set("")
        self.directory.set(str(directory))
        self.status.set("正在校验全部文件的大小和 SHA256…")
        self.model_status.set("校验中 · 不复制、不修改模型")
        self._submit("import", directory=directory, package="auto")

    def synthesize(self):
        if self.busy or not self.pack:
            return
        text = self.text.get("1.0", "end").strip()
        if not text or len(text) > 2000:
            messagebox.showwarning(self.tr("文本长度", "Text Length"), self.tr("请输入 1～2000 字，建议先测试短句。", "Please enter 1-2000 characters."))
            return
        self.player.stop()
        selected_label = self.voice.get()
        if selected_label in ("克隆音色", "Cloned Voice"):
            custom = self.custom_voice_path()
            if custom is None:
                messagebox.showwarning(self.tr("音色不可用", "Voice Unavailable"), self.tr("尚未创建自定义克隆音色。", "No cloned voice found yet."))
                return
            voice = str(custom)
        else:
            voice = next(v for v in self.pack.voices if self._voice_label(v) == selected_label)
        if self.streaming and self.autoplay.get():
            self.player.start_stream()
        self.status.set(self.tr("正在加载 / 合成…", "Loading / Synthesizing…"))
        self._submit("synthesize", text=text, variant=self.variant.get(), voice=voice, threads=int(self.threads.get()))

    def play(self):
        if self.wav:
            try:
                self.player.play(self.wav)
                self.status.set("播放中…")
            except Exception as exc:
                self.status.set(str(exc))
            self._buttons()

    def save(self):
        if self.wav:
            destination = filedialog.asksaveasfilename(title="保存语音", defaultextension=".wav", initialfile=self.wav.name, filetypes=[("WAV 音频", "*.wav")])
            if destination:
                try:
                    shutil.copyfile(self.wav, destination)
                    self.status.set(f"已保存：{destination}")
                except OSError as exc:
                    self.status.set(f"保存失败：{exc}")

    def stop(self):
        self.player.stop()
        if self.busy:
            self.cancelling = True
            self.worker.cancel()
            if self.action == "download":
                self.status.set("正在取消下载…等待当前网络读取返回（最多约 20 秒）。")
            elif self.action == "import":
                self.status.set("正在取消校验…原模型文件不会修改。")
            else:
                if getattr(self.worker.engine, "cooperative_cancel", False):
                    self.status.set("正在停止…等待运行时安全退出，已加载模型会保留。")
                else:
                    self.status.set("正在停止…等待下一个 PCM 边界。" if self.streaming else "正在停止…离线计算可能需要等待当前推理返回。")
        else:
            self.status.set("播放已停止")
        self._buttons()

    def close(self):
        if self.closing:
            return
        self.closing = True
        for panel in self.speech_panels:
            panel.close()
        self.player.stop()
        self.status.set("正在安全退出，等待运行时释放…")
        self._buttons()
        self.worker.shutdown()

    def poll(self):
        try:
            while True:
                event, value = self.worker.events.get_nowait()
                if event == "closed":
                    self.worker.thread.join()
                    self.finish_close()
                    return
                if self.closing:
                    continue
                if event == "status":
                    self.status.set(value)
                elif event == "transfer":
                    self.progress.stop()
                    self.progress.configure(mode="determinate", value=100 * value["completed"] / max(1, value["total"]))
                    speed = f" · 平均 {format_bytes(value['speed'])}/s" if value["speed"] else ""
                    self.transfer.set(f"{format_bytes(value['completed'])} / {format_bytes(value['total'])}{speed} · {value['phase']}\n{value['file']}")
                    if value["phase"] == "完整性复核":
                        self.model_status.set("下载已完成 · 完整性复核中")
                elif event == "unloaded":
                    self.model_status.set("模型已释放 · 下次合成自动加载")
                elif event == "imported":
                    self.pack = value
                    if value.package in self.packages:
                        self.package.set(self.packages[value.package][0])
                    self.directory.set(str(value.root))
                    self.package_directories[value.package] = str(value.root)
                    self._refresh_voice_choices(select_cloned=False)
                    self.variant_box.configure(values=value.variants)
                    self.variant.set(value.variants[0] if value.variants else "P3")
                    self.verified_directories = [str(value.root)] + [p for p in self.verified_directories if p != str(value.root)][:7]
                    self.save_settings()
                    self.model_status.set(f"已校验 · {len(value.voices)} 个音色")
                    schedule = getattr(value, "predictor_schedule", "serial")
                    pkg_label = (getattr(value, "display_name", "") or PACKAGES.get(value.package, (value.package,))[0]) if value.package == "Custom" else PACKAGES.get(value.package, (value.package,))[0]
                    if schedule == "four_round" and not self.four_round_supported:
                        self.status.set("提示：该模型为极速版 four_round 调度，需要 ortts-engine >= v0.5.0，请升级引擎后再合成。")
                    else:
                        self.status.set(f"模型校验通过 · {pkg_label} · {len(value.voices)} 个音色 · schedule={schedule}")
                    self.transfer.set("可开始合成。P3 为轻量版本；P5 仅在模型包支持时开放。")
                elif event == "cloned":
                    self._refresh_voice_choices(select_cloned=True)
                    self.model_status.set(self.tr(f"已加载 · {self.variant.get()} · 克隆音色", f"Loaded · {self.variant.get()} · Cloned Voice"))
                    self.status.set(self.tr(f"音色克隆完成（{value['dim']} 维），已切换并保存为 .f32，可直接合成或导出。",
                                            f"Voice cloned ({value['dim']}-dim) & saved as .f32; ready to synthesize or export."))
                elif event == "audio":
                    self.wav = value["path"]
                    self.last_audio = value
                    seconds = value["seconds"]
                    gen_ms = value.get("generation_ms", -1)
                    api_ms = value.get("api_ms", 0.0)
                    eff_ms = gen_ms if gen_ms and gen_ms > 0 else api_ms
                    rtf = (eff_ms / 1000.0 / seconds) if (seconds > 0 and eff_ms > 0) else 0.0
                    rtf_tag = f" · RTF {rtf:.3f}" if rtf > 0 else ""
                    lenient_tag = "" if value.get("reached_eos", True) else self.tr("（部分语句已自动平滑收尾）", " (tail smoothed)")
                    if self.streaming:
                        self.player.finish()
                        first = value["first_pcm_ms"]
                        self.status.set(self.tr(
                            f"语音已生成 · {seconds:.2f} 秒{rtf_tag}{lenient_tag} · 可重播或保存 WAV",
                            f"Synthesized · {seconds:.2f}s{rtf_tag}{lenient_tag} · Ready to replay or save WAV",
                        ))
                        timing = f"{first:.0f} ms" if first >= 0 else self.tr("未知", "unknown")
                        self.transfer.set(self.tr(
                            f"生成耗时 {eff_ms / 1000.0:.2f}s · RTF {rtf:.3f} · 首 PCM {timing} · {value['chunks']} 个音频块",
                            f"Synth {eff_ms / 1000.0:.2f}s · RTF {rtf:.3f} · First PCM {timing} · {value['chunks']} chunks",
                        ))
                    else:
                        self.status.set(self.tr(
                            f"合成完成 · {seconds:.2f} 秒{rtf_tag}{lenient_tag} · 24 kHz / 单声道 · 模型句柄复用",
                            f"Done · {seconds:.2f}s{rtf_tag}{lenient_tag} · 24 kHz / Mono · Handle reused",
                        ))
                        self.transfer.set(self.tr(
                            f"合成耗时 {eff_ms / 1000.0:.2f}s · RTF {rtf:.3f} · 模型已常驻复用",
                            f"Synth {eff_ms / 1000.0:.2f}s · RTF {rtf:.3f} · Model resident",
                        ))
                        if self.autoplay.get():
                            self.play()
                    self.model_status.set(f"已加载 · {self.variant.get()} · {self.voice.get()}")
                elif event in ("error", "cancelled"):
                    if self.streaming:
                        self.player.stop()
                    self.last_error = value if event == "error" else None
                    self.status.set(value)
                    if event == "error":
                        self.status_label.configure(foreground="#B33A3A")
                    if self.action in ("download", "import"):
                        self.model_status.set("未就绪 · 可重新导入或继续下载")
                    if self.action == "download":
                        self.transfer.set("已验证文件和未完成下载均保留。继续时选择相同位置；不会覆盖原文件。")
                elif event == "done":
                    self.busy = False
                    self.action = None
                    self.cancelling = False
                    if str(self.progress.cget("mode")) == "indeterminate":
                        self.progress.stop()
                        self.progress.configure(mode="determinate", value=0)
                self._buttons()
        except queue.Empty:
            pass
        try:
            if self.player.poll():
                self.status.set("播放结束，可继续合成或保存 WAV。")
                self._buttons()
        except RuntimeError as exc:
            self.status.set(str(exc))
            self._buttons()
        self.root.after(80, self.poll)

    def finish_close(self):
        if any(panel.busy for panel in self.speech_panels):
            self.root.after(80, self.finish_close)
        else:
            self.root.destroy()


def main():
    parser = argparse.ArgumentParser(description="OrTTS 最小桌面 Demo")
    parser.add_argument("--library", type=Path, help="本地 libortts.dylib（默认使用随包运行时）")
    parser.add_argument("--state-dir", type=Path, help="独立测试用用户数据目录")
    parser.add_argument("--smoke", type=Path, metavar="MODEL", help="无窗口执行运行时验收并退出")
    parser.add_argument("--ui-smoke", type=Path, metavar="MODEL", help="真实窗口自动验收后退出")
    parser.add_argument("--speech-ui-smoke", type=Path, metavar="ASSETS", help="第三方语音页面离线验收后退出")
    parser.add_argument("--speech-extra-assets", type=Path, help="Paraformer 本地模型目录")
    parser.add_argument("--speech-fixture", type=Path, help="语音识别验收音频")
    parser.add_argument("--package", choices=PACKAGES, default="Q4")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    if args.speech_ui_smoke and (not args.speech_extra_assets or not args.speech_fixture):
        parser.error("--speech-ui-smoke requires --speech-extra-assets and --speech-fixture")
    if args.speech_ui_smoke and args.ui_smoke:
        parser.error("Run the two GUI suites separately")
    if args.smoke:
        from desktop.smoke import run
        run(args)
        return
    root = tk.Tk()
    app = App(root, args.library, args.state_dir)
    report = None
    if args.ui_smoke:
        from desktop.smoke import ui_run
        report = ui_run(app, args)
    elif args.speech_ui_smoke:
        from desktop.speech_smoke import ui_run
        report = ui_run(app, args)
    root.mainloop()
    if report is not None and report["status"] != "passed":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
