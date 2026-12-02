"""Windows-only safety tests for the WinMM playback queue; no physical device needed."""
from array import array
import hashlib
from pathlib import Path
import queue
from tempfile import TemporaryDirectory
from unittest import TestCase, main, mock, skipUnless
import struct
import sys
import time

from desktop.audio import Player, write_wav
from desktop.engine import Audio

WIN32 = sys.platform == "win32"


@skipUnless(WIN32, "requires the Windows WinMM backend")
class PcmConversionTests(TestCase):
    def test_clips_and_converts(self):
        from windows.audio import _to_pcm16
        samples = array("f", [-2.0, -1.0, 0.0, 1.0, 2.0])
        pcm = _to_pcm16(samples.tobytes())
        values = struct.unpack("<5h", pcm)
        self.assertEqual(values, (-32767, -32767, 0, 32767, 32767))

    def test_rejects_nan(self):
        from windows.audio import _to_pcm16
        with self.assertRaises(ValueError):
            _to_pcm16(array("f", [float("nan")]).tobytes())

    def test_feed_rejects_other_rates(self):
        from windows.audio import StreamPlayer
        player = StreamPlayer()
        try:
            with self.assertRaises(ValueError):
                player.feed(b"\x00\x00\x00\x00", 16000)
        finally:
            player.stop()


@skipUnless(WIN32, "requires the Windows WinMM backend")
class QueueTests(TestCase):
    def test_full_queue_stops_instead_of_blocking(self):
        from windows.audio import StreamPlayer
        player = StreamPlayer()
        try:
            player.active = True
            player.pending = queue.Queue(maxsize=1)
            player.feed(b"\x00\x00\x00\x00", 24000)
            player.feed(b"\x00\x00\x00\x00", 24000)
            self.assertTrue(player.aborted.is_set())
            self.assertIn("播放队列已满", player.errors.get_nowait())
        finally:
            player.active = False
            player.stop()


@skipUnless(WIN32, "uses winsound for whole-file playback")
class WholeFilePlayerTests(TestCase):
    def test_play_tracks_duration_without_process(self):
        audio = Audio(array("f", [0.0] * 2400).tobytes(), 24000, 0.0)
        with TemporaryDirectory() as directory:
            path = Path(directory) / "tone.wav"
            write_wav(audio, path)
            player = Player()
            try:
                with mock.patch("winsound.PlaySound") as play_sound:
                    player.play(path)
                    play_sound.assert_called_once()
                    self.assertIsNone(player.poll())
                    time.sleep(0.12)
                    self.assertTrue(player.poll())
            finally:
                player.stop()

    def test_stop_purges_active_playback(self):
        audio = Audio(array("f", [0.0] * 2400).tobytes(), 24000, 0.0)
        with TemporaryDirectory() as directory:
            path = Path(directory) / "tone.wav"
            write_wav(audio, path)
            player = Player()
            try:
                with mock.patch("winsound.PlaySound") as play_sound:
                    player.play(path)
                    player.stop()
                    play_sound.assert_called_with(None, mock.ANY)
                    self.assertIsNone(player.poll())
            finally:
                player.stop()


@skipUnless(WIN32, "uses msvcrt byte-range locking")
class PackageLockTests(TestCase):
    def test_second_instance_rejected_then_released(self):
        from desktop.download import package_lock
        with TemporaryDirectory() as directory:
            root = Path(directory)
            with package_lock(root):
                with self.assertRaises(RuntimeError):
                    with package_lock(root):
                        pass
            with package_lock(root):
                pass


class DownloadPathTests(TestCase):
    def test_partial_file_in_subdirectory_uses_posix_relative_path(self):
        """WindowsPath stringification previously produced backslashes here."""
        from desktop.download import receive_file
        data = b"manifest-subdirectory" * 64
        with TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "source.bin"
            source.write_bytes(data)
            target = root / "P3" / "predictor" / "predictor.gguf"
            target.parent.mkdir(parents=True)
            entry = {"path": "P3/predictor/predictor.gguf", "bytes": len(data),
                     "sha256": hashlib.sha256(data).hexdigest()}
            receive_file(root, target, entry, "https://invalid.invalid/x", source,
                         lambda text: None, None, lambda *args: None)
            self.assertEqual(target.read_bytes(), data)
            self.assertEqual(list(root.rglob("*.part")), [])


if __name__ == "__main__":
    main()
