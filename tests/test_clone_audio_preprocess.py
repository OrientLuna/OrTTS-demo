import array
import math
from pathlib import Path
import tempfile
import unittest
import wave

from desktop.clone_preprocess import preprocess_pcm_f32, preprocess_wav_inplace


def _sine(freq_hz, sample_rate, duration_s, amplitude=0.05, dc=0.0):
    count = int(sample_rate * duration_s)
    return [dc + amplitude * math.sin(2.0 * math.pi * freq_hz * i / sample_rate) for i in range(count)]


class CloneAudioPreprocessTests(unittest.TestCase):
    def test_removes_dc_trims_silence_and_normalizes_quiet_speech(self):
        sr = 48000
        lead_silence = [0.02 + 1e-4 * math.sin(i) for i in range(int(1.8 * sr))]
        speech = _sine(220.0, sr, 3.2, amplitude=0.01, dc=0.02)
        tail_silence = [0.02 + 1e-4 * math.cos(i) for i in range(int(1.6 * sr))]
        raw = lead_silence + speech + tail_silence

        out = preprocess_pcm_f32(raw, sr)
        self.assertGreater(len(out), int(3.0 * sr))
        self.assertLess(len(out), int(4.0 * sr))
        mean = sum(out) / len(out)
        self.assertLess(abs(mean), 1e-3)
        rms = math.sqrt(sum(v * v for v in out) / len(out))
        self.assertGreater(rms, 0.04)
        self.assertLessEqual(max(abs(v) for v in out), 0.98)

    def test_caps_long_active_speech_to_eight_seconds_highest_energy(self):
        sr = 24000
        low_seg = _sine(180.0, sr, 5.0, amplitude=0.04)
        loud_seg = _sine(260.0, sr, 8.0, amplitude=0.20)
        raw = low_seg + loud_seg
        out = preprocess_pcm_f32(raw, sr)
        self.assertEqual(len(out), 8 * sr)
        # Verify the 8s window selected the high-energy segment (even after RMS scaling,
        # the boundary would not mix 0.04 and 0.20 envelopes; ratio across halves stays ~1.0).
        first_half = math.sqrt(sum(v * v for v in out[: 4 * sr]) / (4 * sr))
        second_half = math.sqrt(sum(v * v for v in out[4 * sr :]) / (4 * sr))
        self.assertAlmostEqual(first_half, second_half, delta=0.01)

    def test_short_clip_falls_back_without_dropping_audio_and_guards_peak(self):
        sr = 24000
        clip = _sine(200.0, sr, 0.6, amplitude=0.05)
        clip[500] = 0.5  # high transient peak
        out = preprocess_pcm_f32(clip, sr)
        self.assertEqual(len(out), len(clip))
        self.assertLessEqual(max(abs(v) for v in out), 0.90)

    def test_preprocess_wav_inplace(self):
        sr = 24000
        raw = [0.0] * int(1.5 * sr) + _sine(220.0, sr, 3.0, amplitude=0.015) + [0.0] * int(1.5 * sr)
        pcm_i16 = array.array("h", (max(-32768, min(32767, int(round(v * 32767.0)))) for v in raw))
        with tempfile.TemporaryDirectory() as tmp:
            wav_path = Path(tmp) / "mic.wav"
            with wave.open(str(wav_path), "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(sr)
                wf.writeframes(pcm_i16.tobytes())
            preprocess_wav_inplace(wav_path)
            with wave.open(str(wav_path), "rb") as wf:
                self.assertEqual(wf.getframerate(), sr)
                self.assertEqual(wf.getnchannels(), 1)
                frames = wf.getnframes()
                self.assertGreater(frames, int(2.8 * sr))
                self.assertLess(frames, int(3.8 * sr))


if __name__ == "__main__":
    unittest.main()
