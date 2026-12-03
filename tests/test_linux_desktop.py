"""Small offline fixtures; no network, GPU or model downloads."""
import hashlib
import gc
import io
import json
import os
import shutil
import sys
from pathlib import Path
import struct
import threading
import time
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase, mock, skipUnless

from desktop.download import CHANNELS, base_url, build_ssl_context, download_error, download_pack, package_lock, parse_manifest, SecureRedirect
from desktop.engine import Audio, DEFAULT_SYNTH_SEEDS, Engine, is_non_eos_error, NON_EOS_USER_MESSAGE
from desktop.models import ALT_MANIFEST_SHA256, APP_VERSION, Cancelled, PACKAGES, package_subdir, trusted_manifest_sha256s, verify_pack
from desktop.recorder import _write_mono_pcm16_wav
from desktop.text_chunk import CHUNK_PAUSE_SAMPLES, split_text_chunks
from linux.audio import StreamPlayer


class DownloadTests(TestCase):
    def tearDown(self):
        # Tk objects must be collected on the GUI thread, not by a later worker.
        self.doCleanups()
        gc.collect()

    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        # macOS aliases /var to /private/var; fixtures must use the canonical root
        # without weakening the downloader's production symlink rejection.
        self.temp_root = Path(self.temp.name).resolve()
        self.root = self.temp_root / "model"
        self.files = {"native/dequant/MANIFEST.json": b"{}", "voices/female.f32": struct.pack("f", 0.1)}
        self.doc = {"schema": "ortts-download-manifest-v1", "model_id": "OrientLuna/OrTTS-Qwen3-LFM-0.6B",
                    "revision": "test", "runtime": {"decoder": {"dequant_manifest": "native/dequant/MANIFEST.json"}},
                    "files": [{"path": n, "bytes": len(b), "sha256": hashlib.sha256(b).hexdigest()}
                              for n, b in self.files.items()]}
        self.pin()
        self.requests = []
        self.opener = mock.patch("desktop.download.open_https", side_effect=self.open)
        self.opener.start()
        self.addCleanup(self.opener.stop)

    def pin(self):
        self.manifest = json.dumps(self.doc).encode()
        entry = ("fixture", "test", hashlib.sha256(self.manifest).hexdigest())
        patcher = mock.patch.dict(PACKAGES, {"Q4": entry, "S15": entry})
        patcher.start()
        self.addCleanup(patcher.stop)

    def open(self, url):
        self.requests.append(url)
        if url.endswith("DOWNLOAD_MANIFEST.json"):
            return io.BytesIO(self.manifest)
        return io.BytesIO(next(b for n, b in self.files.items() if url.endswith(n)))

    def test_complete_and_offline_cache_reuse(self):
        pack = download_pack(self.root, "Q4", "ModelScope")
        self.assertTrue(pack.unchanged())
        self.assertEqual(len(self.requests), 3)
        self.requests.clear()
        download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(self.requests, [])

    def test_cross_version_file_reuse_without_network_payload(self):
        source = Path(self.temp.name) / "old"
        for n, b in self.files.items():
            p = source / n
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(b)
        download_pack(self.root, "Q4", "Hugging Face", reuse_roots=[source])
        self.assertEqual(len(self.requests), 1)
        self.assertNotEqual((source / "voices/female.f32").stat().st_ino,
                            (self.root / "voices/female.f32").stat().st_ino)

    def test_wrong_manifest_sha(self):
        with mock.patch.dict(PACKAGES, {"Q4": ("fixture", "other-revision", "0" * 64)}):
            with self.assertRaisesRegex(ValueError, "不匹配"):
                download_pack(self.root, "Q4", "ModelScope")
        self.assertFalse((self.root / "DOWNLOAD_MANIFEST.json").exists())
        # Self-verification accepts an updated manifest with an unpinned SHA when schema & files match.
        with mock.patch.dict(PACKAGES, {"Q4": ("fixture", "test", "0" * 64)}):
            pack = download_pack(self.root, "Q4", "ModelScope")
            self.assertEqual(pack.package, "Q4")

    def test_wrong_file_sha_preserves_partial(self):
        self.files["voices/female.f32"] = b"oops"
        with self.assertRaisesRegex(ValueError, "SHA256"):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertFalse((self.root / "voices/female.f32").exists())
        self.assertTrue(list(self.root.rglob("*.part*")))

    def test_cancel_preserves_verified_files(self):
        cancel = threading.Event()
        def progress(text):
            if "voices/female" in text:
                cancel.set()
        with self.assertRaises(Cancelled):
            download_pack(self.root, "Q4", "ModelScope", progress, cancel)
        self.assertEqual((self.root / "native/dequant/MANIFEST.json").read_bytes(), b"{}")
        self.assertFalse((self.root / "voices/female.f32").exists())

    def test_existing_bad_file_untouched(self):
        path = self.root / "voices/female.f32"
        path.parent.mkdir(parents=True)
        path.write_bytes(b"OLD!")
        with self.assertRaisesRegex(ValueError, "原样保留"):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(path.read_bytes(), b"OLD!")

    def test_path_escape_rejected_before_payload(self):
        self.doc["files"][0]["path"] = "../escape"
        self.pin()
        with self.assertRaisesRegex(ValueError, "越界"):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(len(self.requests), 1)

    def test_symlink_target_rejected(self):
        self.root.mkdir()
        (self.root / "voices").symlink_to(Path(self.temp.name))
        with self.assertRaisesRegex(ValueError, "软链接|越界"):
            download_pack(self.root, "Q4", "ModelScope")

    def test_short_response_not_published(self):
        self.files["voices/female.f32"] = b""
        with self.assertRaisesRegex(ValueError, "下载未完成"):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertFalse((self.root / "voices/female.f32").exists())

    @skipUnless(sys.platform == "darwin" or os.environ.get("DISPLAY"), "requires Aqua or X display")
    def test_gui_download_worker_import_and_close(self):
        import tkinter as tk
        from desktop.app import App
        window = tk.Tk()
        # Default desktop entry has NO streaming backend: downloads must still work.
        app = App(window, state_dir=self.temp_root / "settings")
        try:
            with mock.patch("desktop.app.messagebox.askyesno", return_value=True), \
                    mock.patch("desktop.app.filedialog.askdirectory", return_value=str(self.temp_root)):
                app.download()
            deadline = time.monotonic() + 10
            while app.busy and time.monotonic() < deadline:
                window.update()
                time.sleep(0.01)
            self.assertFalse(app.busy)
            self.assertIsNone(app.last_error)
            self.assertIsNotNone(app.pack)
            self.assertEqual(app.voice.get(), "女声1")
            self.assertEqual(len(self.requests), 3)
            self.assertEqual(json.loads(app.config_path.read_text())["verified_directories"], [str(app.pack.root)])
            self.assertEqual(str(app.progress.cget("mode")), "determinate")
            self.assertEqual(app.progress.cget("value"), 100)
            self.assertEqual(app.model_status.get(), "已校验 · 1 个音色")
        finally:
            app.close()
            deadline = time.monotonic() + 10
            while app.worker.thread.is_alive() and time.monotonic() < deadline:
                window.update()
                time.sleep(0.01)
            self.assertFalse(app.worker.thread.is_alive())
            try:
                window.destroy()
            except tk.TclError:
                pass

    def partial(self, content=b"ab", whole=b"abcd"):
        self.files["voices/female.f32"] = whole
        self.doc["files"][1].update(bytes=len(whole), sha256=hashlib.sha256(whole).hexdigest())
        self.pin()
        path = self.root / "voices" / f".ortts-{hashlib.sha256(whole).hexdigest()}.part"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def response(self, content, status=206, content_range="bytes 2-3/4"):
        response = io.BytesIO(content)
        response.status = status
        response.headers = {"Content-Range": content_range}
        return response

    def resume_opener(self, response):
        def open(url, offset=0):
            if offset:
                self.assertEqual(offset, 2)
                return response
            return self.open(url)
        return mock.patch("desktop.download.open_https", side_effect=open)

    def test_valid_206_resume(self):
        part = self.partial()
        events = []
        with self.resume_opener(self.response(b"cd")):
            pack = download_pack(self.root, "Q4", "ModelScope", transfer=events.append)
        self.assertTrue(pack.unchanged())
        self.assertFalse(part.exists())
        self.assertEqual((self.root / "voices/female.f32").read_bytes(), b"abcd")
        self.assertIn("断点续传", [e["phase"] for e in events])
        self.assertEqual(events[-1]["completed"], events[-1]["total"])

    def test_range_ignored_does_not_append_full_file(self):
        part = self.partial()
        with self.resume_opener(self.response(b"abcd", status=200)):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual((self.root / "voices/female.f32").read_bytes(), b"abcd")
        self.assertEqual(next(part.parent.glob("*.range-ignored-*")).read_bytes(), b"ab")

    def test_wrong_content_range_leaves_prefix_untouched(self):
        part = self.partial()
        with self.resume_opener(self.response(b"cd", content_range="bytes 1-2/4")):
            with self.assertRaisesRegex(ValueError, "范围不匹配"):
                download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(part.read_bytes(), b"ab")
        self.assertFalse((part.parent / "female.f32").exists())

    def test_bad_partial_sha_is_quarantined_not_promoted(self):
        part = self.partial(b"XX")
        with self.resume_opener(self.response(b"cd")):
            with self.assertRaisesRegex(ValueError, "SHA256"):
                download_pack(self.root, "Q4", "ModelScope")
        self.assertFalse(part.exists())
        self.assertEqual(next(part.parent.glob("*.bad-sha-*")).read_bytes(), b"XXcd")
        download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual((part.parent / "female.f32").read_bytes(), b"abcd")

    def test_full_partial_sha_reused_without_payload(self):
        part = self.partial(b"abcd")
        download_pack(self.root, "Q4", "ModelScope")
        self.assertFalse(part.exists())
        self.assertEqual(len(self.requests), 2)  # Manifest and bridge only.

    def test_partial_symlink_rejected(self):
        part = self.partial()
        part.unlink()
        outside = Path(self.temp.name) / "outside"
        outside.write_bytes(b"keep")
        part.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "越界|软链接"):
            download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(outside.read_bytes(), b"keep")

    def test_cancellation_after_chunk_resumes_only_remaining_bytes(self):
        part = self.partial(content=b"", whole=b"a" * (1024 * 1024 + 4))
        cancel = threading.Event()
        def transfer(value):
            if value["file"] == "voices/female.f32" and value["completed"] > 2:
                cancel.set()
        with self.assertRaises(Cancelled):
            download_pack(self.root, "Q4", "ModelScope", cancel=cancel, transfer=transfer)
        self.assertEqual(part.stat().st_size, 1024 * 1024)
        cancel.clear()
        def open(url, offset=0):
            if offset:
                self.assertEqual(offset, 1024 * 1024)
                return self.response(b"aaaa", content_range=f"bytes {offset}-{offset + 3}/{offset + 4}")
            return self.open(url)
        with mock.patch("desktop.download.open_https", side_effect=open):
            download_pack(self.root, "Q4", "ModelScope", cancel=cancel)
        self.assertEqual((part.parent / "female.f32").stat().st_size, 1024 * 1024 + 4)

    def test_http_errors_are_actionable(self):
        from urllib.error import HTTPError, URLError
        self.assertIn("切换", download_error(HTTPError("https://example.invalid", 401, "Unauthorized", {}, None)))
        self.assertIn("网络", download_error(URLError("offline")))

    def test_same_directory_writer_lock(self):
        self.root.mkdir()
        with package_lock(self.root):
            with self.assertRaisesRegex(RuntimeError, "另一实例"):
                download_pack(self.root, "Q4", "ModelScope")
        self.assertEqual(self.requests, [])
        download_pack(self.root, "Q4", "ModelScope")

    def test_https_downgrade_rejected_before_following(self):
        with self.assertRaisesRegex(ValueError, "重定向"):
            SecureRedirect().redirect_request(None, None, 302, "", {}, "http://example.invalid")

    def wait_ui(self, window, condition):
        deadline = time.monotonic() + 10
        while not condition() and time.monotonic() < deadline:
            window.update()
            time.sleep(0.01)
        self.assertTrue(condition(), "GUI/worker did not reach expected state")

    def gui(self):
        import tkinter as tk
        from desktop.app import App
        window = tk.Tk()
        app = App(window, state_dir=self.temp_root / "settings")
        window.update()
        def cleanup():
            app.close()
            self.wait_ui(window, lambda: not app.worker.thread.is_alive())
            try:
                window.destroy()
            except tk.TclError:
                pass
        self.addCleanup(cleanup)
        return window, app

    @skipUnless(sys.platform == "darwin" or os.environ.get("DISPLAY"), "requires Aqua or X display")
    def test_gui_decline_download_never_connects(self):
        window, app = self.gui()
        with mock.patch("desktop.app.messagebox.askyesno", return_value=False), \
                mock.patch("desktop.app.filedialog.askdirectory") as choose:
            app.download()
        self.assertEqual(self.requests, [])
        choose.assert_not_called()
        self.assertFalse(app.busy)

    @skipUnless(sys.platform == "darwin" or os.environ.get("DISPLAY"), "requires Aqua or X display")
    def test_gui_http_failure_reenables_controls(self):
        from urllib.error import HTTPError
        window, app = self.gui()
        with mock.patch("desktop.app.messagebox.askyesno", return_value=True), \
                mock.patch("desktop.app.filedialog.askdirectory", return_value=str(self.temp_root)), \
                mock.patch("desktop.download.open_https", side_effect=HTTPError("https://example.invalid", 401, "Unauthorized", {}, None)):
            app.download()
            self.wait_ui(window, lambda: not app.busy)
        self.assertIn("401", app.last_error)
        self.assertIn("切换", app.status.get())
        self.assertEqual(str(app.download_button.cget("state")), "normal")
        self.assertEqual(str(app.synth_button.cget("state")), "disabled")
        self.assertIsNone(app.pack)

    @skipUnless(sys.platform == "darwin" or os.environ.get("DISPLAY"), "requires Aqua or X display")
    def test_gui_cancel_then_continue(self):
        window, app = self.gui()
        reading, release = threading.Event(), threading.Event()
        class Delayed(io.BytesIO):
            def read(self, size=-1):
                reading.set()
                release.wait(5)
                return super().read(size)
        def open(url, offset=0):
            if url.endswith("voices/female.f32"):
                return Delayed(self.files["voices/female.f32"])
            return self.open(url)
        with mock.patch("desktop.app.messagebox.askyesno", return_value=True), \
                mock.patch("desktop.app.filedialog.askdirectory", return_value=str(self.temp_root)), \
                mock.patch("desktop.download.open_https", side_effect=open):
            try:
                app.download()
                # The worker does not need Tk to reach the mocked blocking read.
                # Do not let Aqua's initial redraw consume its timeout first.
                self.assertTrue(reading.wait(5), "worker did not start reading")
                self.assertEqual(app.stop_button.cget("text"), "取消下载")
                app.stop()
                release.set()
                self.wait_ui(window, lambda: not app.busy)
                self.assertIsNone(app.pack)
                self.assertIsNone(app.last_error)
                self.assertIn("取消", app.status.get())
                self.assertEqual(str(app.download_button.cget("state")), "normal")
                app.download()
                self.wait_ui(window, lambda: not app.busy)
                self.assertIsNotNone(app.pack)
                self.assertIsNone(app.last_error)
                self.assertEqual(len([u for u in self.requests if "MANIFEST.json" in u and "dequant" not in u]), 1)
            finally:
                release.set()

    @skipUnless(sys.platform == "darwin" or os.environ.get("DISPLAY"), "requires Aqua or X display")
    def test_gui_cancel_during_network_timeout_is_not_error(self):
        window, app = self.gui()
        connecting, release = threading.Event(), threading.Event()
        def timeout(url, offset=0):
            connecting.set()
            release.wait(5)
            raise TimeoutError("network timed out after cancel")
        with mock.patch("desktop.app.messagebox.askyesno", return_value=True), \
                mock.patch("desktop.app.filedialog.askdirectory", return_value=str(self.temp_root)), \
                mock.patch("desktop.download.open_https", side_effect=timeout):
            try:
                app.download()
                self.assertTrue(connecting.wait(5), "worker did not start connecting")
                app.stop()
                release.set()
                self.wait_ui(window, lambda: not app.busy)
                self.assertIsNone(app.last_error)
                self.assertIn("取消", app.status.get())
            finally:
                release.set()

    def test_build_ssl_context_falls_back_to_system_ca_when_openssl_dir_missing(self):
        fake_paths = SimpleNamespace(cafile="/nonexistent/miniforge3/ssl/cert.pem", capath=None)
        def fake_is_file(path_obj):
            return str(path_obj) == "/etc/ssl/cert.pem"
        with mock.patch("desktop.download.sys.platform", "darwin"), \
                mock.patch("desktop.download.ssl.get_default_verify_paths", return_value=fake_paths), \
                mock.patch.object(Path, "is_file", fake_is_file), \
                mock.patch("desktop.download.ssl.create_default_context", return_value="TLS_CTX") as create_ctx:
            self.assertEqual(build_ssl_context(), "TLS_CTX")
            create_ctx.assert_called_once_with(cafile="/etc/ssl/cert.pem")

    def test_channels_include_hf_mirror_and_trusted_alternate_manifest_sha(self):
        self.assertEqual(list(CHANNELS), ["ModelScope", "HF Mirror", "Hugging Face"])
        rev = PACKAGES["S15"][1]
        self.assertEqual(
            base_url("S15", "HF Mirror"),
            f"https://hf-mirror.com/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/{rev}/variants/v0.5-s15/",
        )
        self.assertEqual(
            base_url("S15", "Hugging Face"),
            f"https://huggingface.co/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/{rev}/variants/v0.5-s15/",
        )
        for pkg in ("S15", "G4", "P5"):
            self.assertEqual(len(trusted_manifest_sha256s(pkg)), 2)

        payload = b"hello"
        bridge_doc = b'{"weights": []}'
        voice_doc = b"\x00" * 4096
        alt_manifest = {
            "schema": "ortts-download-manifest-v1",
            "model_id": "OrientLuna/OrTTS-Qwen3-LFM-0.6B",
            "revision": PACKAGES["S15"][1],
            "base_url": base_url("S15", "Hugging Face"),
            "files": [
                {"path": "native/model.gguf", "bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest()},
                {"path": "native/bridge/MANIFEST.json", "bytes": len(bridge_doc), "sha256": hashlib.sha256(bridge_doc).hexdigest()},
                {"path": "voices/female.f32", "bytes": len(voice_doc), "sha256": hashlib.sha256(voice_doc).hexdigest()},
            ],
        }
        raw = json.dumps(alt_manifest).encode("utf-8")
        alt_sha = hashlib.sha256(raw).hexdigest()
        self.assertEqual(parse_manifest(raw, "S15")["base_url"], alt_manifest["base_url"])
        pack_dir = self.temp_root / "hf-pack"
        (pack_dir / "native" / "bridge").mkdir(parents=True)
        (pack_dir / "voices").mkdir(parents=True)
        (pack_dir / "DOWNLOAD_MANIFEST.json").write_bytes(raw)
        (pack_dir / "native" / "model.gguf").write_bytes(payload)
        (pack_dir / "native" / "bridge" / "MANIFEST.json").write_bytes(bridge_doc)
        (pack_dir / "voices" / "female.f32").write_bytes(voice_doc)
        verified = verify_pack(pack_dir, "S15")
        self.assertEqual(verified.manifest_sha256, alt_sha)
        # Wrong schema is still rejected.
        bad_manifest = dict(alt_manifest, schema="wrong-schema")
        with self.assertRaises(ValueError):
            parse_manifest(json.dumps(bad_manifest).encode("utf-8"), "S15")
        self.assertEqual(package_subdir("S15"), "v0.5-s15")
        self.assertEqual(package_subdir("G4"), "v0.5-g4")
        self.assertEqual(package_subdir("P5"), "v0.5-p5")
        self.assertEqual(APP_VERSION, "0.5.1-fix.1")

    def test_text_chunker_splits_long_repeated_text_within_budget(self):
        short = "单段短文本测试。"
        self.assertEqual(split_text_chunks(short), [short])

        para = (
            "沉痛通知，巴菲特不幸离世。根据遗嘱，我被指定为秘密继承人，今天需要前往遗产继承公证仪式。"
            "目前尚缺50元路费。若你愿意提供这笔过桥资金，待遗产交割完成后，我将无偿赠予你伯克希尔5%的股份，"
            "并授予你终身股东大会出席资格。机会只留给有远见的价值投资者 机不可失。"
        )
        chunks = split_text_chunks(f"{para}\n{para}", max_chars=90)
        self.assertGreaterEqual(len(chunks), 4)
        for chunk in chunks:
            self.assertTrue(chunk.strip())
            self.assertLessEqual(len(chunk), 90)
        self.assertEqual(split_text_chunks("a" * 205, max_chars=90), ["a" * 90, "a" * 90, "a" * 25])

    def test_engine_synthesize_chunks_long_text_with_pause_and_cancel(self):
        engine = object.__new__(Engine)
        engine.handle = object()
        engine._owner = lambda: None
        seen_texts = []
        sink_calls = []

        def fake_once(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            seen_texts.append(text)
            part = struct.pack("<2f", 0.25, -0.25)
            if pcm_sink is not None:
                pcm_sink(part, 24000)
            return Audio(part, 24000, 100.0, 20.0, 1, 80.0)

        engine._synthesize_once = fake_once
        long_text = "第一句测试内容在这里。第二句测试内容也足够长，" + ("非常长的一段话。" * 15)
        cancel = threading.Event()
        audio = engine.synthesize(long_text, cancel, pcm_sink=lambda b, r: sink_calls.append((len(b), r)))
        self.assertGreaterEqual(len(seen_texts), 2)
        expected_bytes = len(seen_texts) * 8 + (len(seen_texts) - 1) * CHUNK_PAUSE_SAMPLES * 4
        self.assertEqual(len(audio.f32), expected_bytes)
        self.assertEqual(audio.api_ms, len(seen_texts) * 100.0)
        self.assertEqual(audio.generation_ms, len(seen_texts) * 80.0)
        self.assertEqual(audio.first_pcm_ms, 20.0)
        self.assertEqual(sink_calls[1], (CHUNK_PAUSE_SAMPLES * 4, 24000))

        # Cancelling after the first chunk aborts before starting the second chunk.
        seen_texts.clear()
        def cancel_after_first(text, cancel_ev, max_tokens=513, pcm_sink=None, seed=42):
            seen_texts.append(text)
            cancel_ev.set()
            return Audio(struct.pack("<2f", 0.1, 0.1), 24000, 10.0, -1.0, 0, 8.0)

        engine._synthesize_once = cancel_after_first
        with self.assertRaises(Cancelled):
            engine.synthesize(long_text, threading.Event())
        self.assertEqual(len(seen_texts), 1)

    def test_recorder_rejects_all_silent_audio_and_macos_plist_has_mic_permission(self):
        wav_path = self.temp_root / "silent.wav"
        with self.assertRaisesRegex(RuntimeError, "静音"):
            _write_mono_pcm16_wav(wav_path, 48000, b"\x00\x00" * 100)
        ok_wav = self.temp_root / "tone.wav"
        _write_mono_pcm16_wav(ok_wav, 48000, struct.pack("<2h", 1200, -1200))
        self.assertTrue(ok_wav.is_file())
        build_py = Path(__file__).resolve().parents[1] / "desktop/packaging/build_macos.py"
        self.assertIn("NSMicrophoneUsageDescription", build_py.read_text(encoding="utf-8"))

    def test_engine_non_eos_recovery_retries_seeds_splits_and_reports_friendly_error(self):
        engine = object.__new__(Engine)
        engine.handle = object()
        engine._owner = lambda: None
        seen_calls = []

        # 1) First seed hits LC requires real EOS; shifted seed recovers cleanly.
        def retry_seed_recovers(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            seen_calls.append((text, seed))
            if seed == DEFAULT_SYNTH_SEEDS[0]:
                raise RuntimeError("OrTTS (2): LC requires real EOS, not LoopStop/max_tokens")
            return Audio(struct.pack("<2f", 0.2, -0.2), 24000, 50.0, 10.0, 1, 40.0)

        engine._synthesize_once = retry_seed_recovers
        audio = engine.synthesize("测试单句自动更换随机种子恢复。", threading.Event())
        self.assertEqual([s for _, s in seen_calls], list(DEFAULT_SYNTH_SEEDS[:2]))
        self.assertEqual(len(audio.f32), 8)

        # 2) All 3 seeds fail on a >30-char sentence -> sub-splits into >=2 pieces with 120ms pause.
        seen_calls.clear()
        def split_recovers(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            seen_calls.append((text, seed))
            if len(text) > 30:
                raise RuntimeError("OrTTS (2): LC refuses synthetic EOF after max_tokens/LoopStop")
            return Audio(struct.pack("<2f", 0.3, -0.3), 24000, 30.0, 5.0, 1, 20.0)

        engine._synthesize_once = split_recovers
        long_single = "前一半比较长的测试内容放在这里，后面接着后一半同样比较长的测试内容用来触发对半切分。"
        merged = engine.synthesize(long_single, threading.Event())
        self.assertEqual([s for _, s in seen_calls[:3]], list(DEFAULT_SYNTH_SEEDS))
        sub_calls = seen_calls[3:]
        self.assertGreaterEqual(len(sub_calls), 2)
        self.assertEqual(len(merged.f32), len(sub_calls) * 8 + (len(sub_calls) - 1) * CHUNK_PAUSE_SAMPLES * 4)

        # 3) <=30-char chunk failing all seeds raises friendly Chinese message.
        seen_calls.clear()
        engine._synthesize_once = lambda *a, **kw: (_ for _ in ()).throw(
            RuntimeError("OrTTS (2): LC requires real EOS, not LoopStop/max_tokens")
        )
        with self.assertRaises(RuntimeError) as ctx:
            engine.synthesize("短句始终不结束。", threading.Event())
        self.assertEqual(str(ctx.exception), NON_EOS_USER_MESSAGE)
        self.assertTrue(is_non_eos_error("OrTTS (2): LC requires real EOS, not LoopStop/max_tokens"))

        # 4) Unrelated runtime error fails immediately without seed retry.
        attempts = []
        def unrelated_error(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            attempts.append(seed)
            raise RuntimeError("disk I/O failure")

        engine._synthesize_once = unrelated_error
        with self.assertRaisesRegex(RuntimeError, "disk I/O failure"):
            engine.synthesize("普通错误不重试。", threading.Event())
        self.assertEqual(attempts, [DEFAULT_SYNTH_SEEDS[0]])

    def test_engine_lenient_non_eos_streaming_and_offline_fallback(self):
        engine = object.__new__(Engine)
        engine.handle = object()
        engine._owner = lambda: None

        # 1) Streaming lenient non-EOS returns immediately without duplicate playback.
        calls = []
        streamed = []

        def stream_lenient(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            calls.append(seed)
            part = struct.pack("<2f", 0.25, 0.0)
            if pcm_sink is not None:
                pcm_sink(part, 24000)
            return Audio(part, 24000, 40.0, 12.0, 1, 35.0, stop_reason="max_tokens", reached_eos=False)

        engine._synthesize_once = stream_lenient
        res = engine.synthesize("流式宽容收尾测试。", threading.Event(), pcm_sink=lambda b, r: streamed.append((len(b), r)))
        self.assertEqual(calls, [DEFAULT_SYNTH_SEEDS[0]])
        self.assertEqual(len(streamed), 1)
        self.assertFalse(res.reached_eos)
        self.assertEqual(res.stop_reason, "max_tokens")

        # 2) Offline lenient non-EOS retries shifted seed and upgrades if a later seed reaches EOS.
        calls.clear()

        def offline_recovers_on_second_seed(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            calls.append(seed)
            if seed == DEFAULT_SYNTH_SEEDS[0]:
                return Audio(struct.pack("<2f", 0.1, 0.0), 24000, 40.0, -1.0, 0, 35.0, stop_reason="max_tokens", reached_eos=False)
            return Audio(struct.pack("<2f", 0.2, 0.3), 24000, 30.0, -1.0, 0, 25.0, stop_reason="eos", reached_eos=True)

        engine._synthesize_once = offline_recovers_on_second_seed
        res = engine.synthesize("离线换种子恢复。", threading.Event())
        self.assertEqual(calls, list(DEFAULT_SYNTH_SEEDS[:2]))
        self.assertTrue(res.reached_eos)
        self.assertEqual(res.stop_reason, "eos")

        # 3) Offline lenient non-EOS falls back to smoothed lenient audio instead of raising if none reaches EOS.
        calls.clear()

        def offline_always_lenient(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            calls.append(seed)
            return Audio(struct.pack("<2f", 0.15, 0.0), 24000, 25.0, -1.0, 0, 20.0, stop_reason="loop_stop", reached_eos=False)

        engine._synthesize_once = offline_always_lenient
        res = engine.synthesize("短句始终宽容结束。", threading.Event())
        self.assertEqual(calls, list(DEFAULT_SYNTH_SEEDS))
        self.assertFalse(res.reached_eos)
        self.assertEqual(res.stop_reason, "loop_stop")

        # 4) Multi-chunk merge marks reached_eos=False when any chunk is lenient non-EOS.
        chunk_idx = {"n": 0}

        def mixed_chunks(text, cancel, max_tokens=513, pcm_sink=None, seed=42):
            idx = chunk_idx["n"]
            chunk_idx["n"] += 1
            if idx == 1:
                return Audio(struct.pack("<2f", 0.2, 0.0), 24000, 20.0, 5.0, 1, 15.0, stop_reason="max_tokens", reached_eos=False)
            return Audio(struct.pack("<2f", 0.2, 0.2), 24000, 20.0, 5.0, 1, 15.0, stop_reason="eos", reached_eos=True)

        engine._synthesize_once = mixed_chunks
        long_text = "第一句正常结束。" + ("第二句故意拖长到下一分段去测试合并标记。" * 6)
        merged = engine.synthesize(long_text, threading.Event(), pcm_sink=lambda b, r: None)
        self.assertFalse(merged.reached_eos)
        self.assertEqual(merged.stop_reason, "max_tokens")


class StreamTests(TestCase):
    @skipUnless(sys.platform.startswith("linux") and shutil.which("aplay"), "requires Linux alsa-utils")
    def test_alsa_null_pcm_eof_and_stop(self):
        player = StreamPlayer("null")
        self.addCleanup(player.stop)
        for i in range(2):
            player.start_stream()
            player.feed(struct.pack("2400f", *([0.1] * 2400)), 24000)
            if i == 0:
                player.finish()
                player.thread.join(10)
                self.assertFalse(player.thread.is_alive())
                self.assertTrue(player.poll())
            else:
                player.stop()
                self.assertIsNone(player.process)

    def test_callback_queue_bounded(self):
        import queue
        player = StreamPlayer()
        player.active = True
        player.pending = queue.Queue(maxsize=1)
        player.feed(b"\x00" * 4, 24000)
        player.feed(b"\x00" * 4, 24000)
        self.assertTrue(player.aborted.is_set())
        with self.assertRaisesRegex(RuntimeError, "队列已满"):
            player.poll()
        player.stop()
