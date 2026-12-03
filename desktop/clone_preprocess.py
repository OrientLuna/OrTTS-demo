"""Lightweight mic recording cleanup before ECAPA-TDNN speaker extraction."""

from array import array
import math
from pathlib import Path
import wave


_TARGET_RMS = 0.08
_MIN_GAIN = 0.25
_MAX_GAIN = 10.0
_PEAK_CEIL = 0.89
_HARD_CLIP = 0.98
_MIN_SPEECH_S = 1.0
_MAX_SPEECH_S = 8.0


def preprocess_pcm_f32(samples, sample_rate):
    """Remove DC offset, trim leading/trailing silence (3-8s cap), and normalize RMS."""
    n = len(samples)
    if n == 0 or sample_rate <= 0:
        return list(samples)

    cleaned = [float(x) if math.isfinite(x) else 0.0 for x in samples]
    mean = sum(cleaned) / n
    work = [x - mean for x in cleaned]

    frame_len = max(1, (sample_rate * 20) // 1000)
    hop_len = max(1, (sample_rate * 10) // 1000)
    start_sample = 0
    end_sample = n

    if n > frame_len:
        num_frames = 1 + (n - frame_len) // hop_len
        rms_frames = []
        for f in range(num_frames):
            s = f * hop_len
            e = 0.0
            for k in range(frame_len):
                v = work[s + k]
                e += v * v
            rms_frames.append(math.sqrt(e / frame_len))

        sorted_rms = sorted(rms_frames)
        p10 = sorted_rms[min(num_frames - 1, int(0.10 * (num_frames - 1)))]
        p95 = sorted_rms[min(num_frames - 1, int(0.95 * (num_frames - 1)))]
        if p95 > 1e-4:
            thr = max(0.0005, min(0.45 * p95, max(0.15 * p95, 2.5 * p10)))
            first = -1
            last = -1
            for f, val in enumerate(rms_frames):
                if val >= thr:
                    if first < 0:
                        first = f
                    last = f
            if first >= 0 and last >= first:
                margin = (sample_rate * 150) // 1000
                cand_start = max(0, first * hop_len - margin)
                cand_end = min(n, last * hop_len + frame_len + margin)
                if cand_end - cand_start >= int(_MIN_SPEECH_S * sample_rate):
                    start_sample = cand_start
                    end_sample = cand_end

    max_samples = int(_MAX_SPEECH_S * sample_rate)
    if end_sample - start_sample > max_samples > 0:
        win_energy = sum(work[i] * work[i] for i in range(start_sample, start_sample + max_samples))
        best_energy = win_energy
        best_start = start_sample
        for i in range(start_sample + max_samples, end_sample):
            add = work[i]
            rem = work[i - max_samples]
            win_energy += add * add - rem * rem
            if win_energy > best_energy:
                best_energy = win_energy
                best_start = i - max_samples + 1
        start_sample = best_start
        end_sample = best_start + max_samples

    out = work[start_sample:end_sample]
    out_len = len(out)
    if out_len == 0:
        return work

    sq = 0.0
    peak = 0.0
    for v in out:
        sq += v * v
        av = abs(v)
        if av > peak:
            peak = av
    rms = math.sqrt(sq / out_len)
    if rms > 1e-5 and peak > 1e-5:
        max_safe_gain = min(_MAX_GAIN, _PEAK_CEIL / peak)
        gain = max(_MIN_GAIN, min(_TARGET_RMS / rms, max_safe_gain))
        for i in range(out_len):
            v = out[i] * gain
            if v > _HARD_CLIP:
                v = _HARD_CLIP
            elif v < -_HARD_CLIP:
                v = -_HARD_CLIP
            out[i] = v
    return out


def preprocess_wav_inplace(wav_path):
    """Preprocess a mono 16-bit PCM WAV recording in-place."""
    path = Path(wav_path)
    with wave.open(str(path), "rb") as wf:
        channels = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        sample_rate = wf.getframerate()
        raw = wf.readframes(wf.getnframes())
    if channels != 1 or sampwidth != 2 or not raw:
        return
    pcm_i16 = array("h")
    pcm_i16.frombytes(raw)
    samples = [s / 32768.0 for s in pcm_i16]
    processed = preprocess_pcm_f32(samples, sample_rate)
    if not processed:
        return
    out_i16 = array("h", (max(-32768, min(32767, int(round(v * 32767.0)))) for v in processed))
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(out_i16.tobytes())
