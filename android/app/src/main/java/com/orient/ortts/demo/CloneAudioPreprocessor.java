package com.orient.ortts.demo;

import java.util.Arrays;

/**
 * Lightweight mic recording cleanup before ECAPA-TDNN speaker extraction:
 * 1) DC offset removal;
 * 2) adaptive energy-threshold leading/trailing silence trim (retaining 3-8s active window);
 * 3) RMS + peak-safe loudness normalization.
 */
final class CloneAudioPreprocessor {
    private static final float TARGET_RMS = 0.08f;
    private static final float MIN_GAIN = 0.25f;
    private static final float MAX_GAIN = 10.0f;
    private static final float PEAK_CEIL = 0.89f;
    private static final float HARD_CLIP = 0.98f;
    private static final float MIN_SPEECH_S = 1.0f;
    private static final float MAX_SPEECH_S = 8.0f;

    private CloneAudioPreprocessor() {}

    static float[] preprocess(float[] pcm, int sampleRate) {
        if (pcm == null || pcm.length == 0 || sampleRate <= 0) {
            return pcm;
        }
        int n = pcm.length;
        float[] work = new float[n];
        double sum = 0.0;
        for (int i = 0; i < n; i++) {
            float v = Float.isFinite(pcm[i]) ? pcm[i] : 0.0f;
            work[i] = v;
            sum += v;
        }
        float mean = (float) (sum / n);
        for (int i = 0; i < n; i++) {
            work[i] -= mean;
        }

        int frameLen = Math.max(1, (sampleRate * 20) / 1000);
        int hopLen = Math.max(1, (sampleRate * 10) / 1000);
        int startSample = 0;
        int endSample = n;
        if (n > frameLen) {
            int numFrames = 1 + (n - frameLen) / hopLen;
            float[] rmsFrames = new float[numFrames];
            for (int f = 0; f < numFrames; f++) {
                int s = f * hopLen;
                double e = 0.0;
                for (int k = 0; k < frameLen; k++) {
                    float v = work[s + k];
                    e += v * v;
                }
                rmsFrames[f] = (float) Math.sqrt(e / frameLen);
            }
            float[] sorted = Arrays.copyOf(rmsFrames, numFrames);
            Arrays.sort(sorted);
            float p10 = sorted[Math.min(numFrames - 1, (int) (0.10f * (numFrames - 1)))];
            float p95 = sorted[Math.min(numFrames - 1, (int) (0.95f * (numFrames - 1)))];
            if (p95 > 1e-4f) {
                float rawThr = Math.max(0.15f * p95, 2.5f * p10);
                float thr = Math.max(0.0005f, Math.min(0.45f * p95, rawThr));
                int first = -1;
                int last = -1;
                for (int f = 0; f < numFrames; f++) {
                    if (rmsFrames[f] >= thr) {
                        if (first < 0) {
                            first = f;
                        }
                        last = f;
                    }
                }
                if (first >= 0 && last >= first) {
                    int margin = (sampleRate * 150) / 1000;
                    int candStart = Math.max(0, first * hopLen - margin);
                    int candEnd = Math.min(n, last * hopLen + frameLen + margin);
                    if (candEnd - candStart >= (int) (MIN_SPEECH_S * sampleRate)) {
                        startSample = candStart;
                        endSample = candEnd;
                    }
                }
            }
        }

        int maxSamples = (int) (MAX_SPEECH_S * sampleRate);
        if (endSample - startSample > maxSamples && maxSamples > 0) {
            double winEnergy = 0.0;
            for (int i = startSample; i < startSample + maxSamples; i++) {
                double v = work[i];
                winEnergy += v * v;
            }
            double bestEnergy = winEnergy;
            int bestStart = startSample;
            for (int i = startSample + maxSamples; i < endSample; i++) {
                double add = work[i];
                double rem = work[i - maxSamples];
                winEnergy += add * add - rem * rem;
                if (winEnergy > bestEnergy) {
                    bestEnergy = winEnergy;
                    bestStart = i - maxSamples + 1;
                }
            }
            startSample = bestStart;
            endSample = bestStart + maxSamples;
        }

        int outLen = endSample - startSample;
        float[] out = Arrays.copyOfRange(work, startSample, endSample);
        double sq = 0.0;
        float peak = 0.0f;
        for (int i = 0; i < outLen; i++) {
            float v = out[i];
            sq += v * v;
            float av = Math.abs(v);
            if (av > peak) {
                peak = av;
            }
        }
        float rms = (float) Math.sqrt(sq / Math.max(1, outLen));
        if (rms > 1e-5f && peak > 1e-5f) {
            float maxSafeGain = Math.min(MAX_GAIN, PEAK_CEIL / peak);
            float gain = Math.min(TARGET_RMS / rms, maxSafeGain);
            gain = Math.max(MIN_GAIN, gain);
            for (int i = 0; i < outLen; i++) {
                float v = out[i] * gain;
                if (v > HARD_CLIP) {
                    v = HARD_CLIP;
                } else if (v < -HARD_CLIP) {
                    v = -HARD_CLIP;
                }
                out[i] = v;
            }
        }
        return out;
    }
}
