#!/usr/bin/env python3
"""Hash an existing model-only directory into a local manifest. Never copy or download assets."""
import argparse, json
from pathlib import Path
from run import sha


def detect_decoder_kind(root):
    if (root / 'native/lc/runtime.json').is_file() and (root / 'native/dequant/MANIFEST.json').is_file():
        return 'liquidcodec'
    return 'qwen_lfm'


def detect_predictor_schedule(root, variant, explicit_schedule=None):
    if variant != 'P3':
        return 'serial'
    if explicit_schedule:
        return explicit_schedule
    for name in ('model.json', 'download-manifest.json', 'DOWNLOAD_MANIFEST.json'):
        p = root / name
        if p.is_file():
            try:
                doc = json.loads(p.read_text())
            except ValueError:
                continue
            rt = doc.get('runtime') or {}
            if isinstance(rt, dict):
                pred = rt.get('predictor') or {}
                if isinstance(pred, dict) and isinstance(pred.get('schedule'), str) and pred['schedule'].strip():
                    return pred['schedule'].strip()
                for k in ('p3_schedule', 'predictor_schedule'):
                    if isinstance(rt.get(k), str) and rt[k].strip():
                        return rt[k].strip()
    p3_cfg = root / 'P3/predictor/config.json'
    if p3_cfg.is_file():
        try:
            cfg = json.loads(p3_cfg.read_text())
        except ValueError:
            cfg = {}
        if isinstance(cfg, dict):
            if isinstance(cfg.get('predictor_schedule'), str) and cfg['predictor_schedule'].strip():
                return cfg['predictor_schedule'].strip()
            if isinstance(cfg.get('p3_four_round'), bool):
                return 'four_round' if cfg['p3_four_round'] else 'serial'
    return 'serial'


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--assets', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--allow-external-assets', action='store_true')
    p.add_argument('--variant', choices=['P3', 'P5'], default='P3')
    p.add_argument('--decoder', default='tokenizer-b260k-MIXED_Q4_0.gguf')
    p.add_argument('--p3-source', default='P3/predictor')
    p.add_argument('--p3-schedule', choices=['serial', 'four_round'])
    p.add_argument('--standard-voices', action='store_true')
    p.add_argument('--speaker', default='voices/female.f32')
    a = p.parse_args()
    root = a.assets.resolve()
    decoder_kind = detect_decoder_kind(root)
    prefix = 'native/' if (root / 'native/model.gguf').is_file() else ''
    if decoder_kind == 'liquidcodec':
        paths = {
            'model': prefix + 'model.gguf',
            'bridge_manifest': prefix + 'dequant/MANIFEST.json',
            'lc_runtime': prefix + 'lc/runtime.json',
            'speaker': a.speaker,
        }
    else:
        paths = {
            'model': prefix + 'model.gguf',
            'bridge_manifest': prefix + 'bridge/MANIFEST.json',
            'decoder': prefix + a.decoder,
            'base_decoder': prefix + 'tokenizer-LFM2.5-Audio-1.5B-Q4_0.gguf',
            'vocoder': prefix + 'vocoder-LFM2.5-Audio-1.5B-Q4_0.gguf',
            'speaker': a.speaker,
        }
    if a.standard_voices:
        paths['speaker'] = 'voices/female.f32'
    if a.variant == 'P3':
        p3_bin = 'predictor.gguf' if (root / a.p3_source / 'predictor.gguf').is_file() else 'predictor.safetensors'
        paths.update(
            p3_weights=a.p3_source + '/' + p3_bin,
            p3_config=a.p3_source + '/config.json',
            p3_talker_config=a.p3_source + '/talker_config.json',
        )
    if a.out.exists():
        raise ValueError('Never overwrite a manifest')
    if a.out.resolve().parent != root:
        raise ValueError('Write manifest directly inside the explicit assets root')
    files = {}
    for k, n in paths.items():
        if Path(n).is_absolute() or '..' in Path(n).parts:
            raise ValueError('Asset aliases must be relative without parent traversal')
        v = (root / n).resolve()
        if (not a.allow_external_assets and not v.is_relative_to(root)) or not v.is_file():
            raise ValueError('Missing or escaping ' + k)
        files[k] = {'path': n, 'bytes': v.stat().st_size, 'sha256': sha(v)}
    schedule = detect_predictor_schedule(root, a.variant, a.p3_schedule)
    doc = {
        'schema': 'ortts-demo-assets-v1',
        'variant': a.variant,
        'decoder_kind': decoder_kind,
        'runtime': {
            'schema': 'ortts-runtime-v1',
            'decoder': {'kind': decoder_kind},
            'predictor': {'schedule': schedule},
        },
        'files': files,
    }
    if a.standard_voices:
        voices = {}
        voice_meta = {
            'female': {'languages': ['zh', 'en'], 'description': 'Warm, clear bilingual female voice (default anchor).'},
            'female_2': {'languages': ['zh', 'en'], 'description': 'Bright, expressive bilingual female voice.'},
            'male': {'languages': ['zh', 'en'], 'description': 'Neutral, natural bilingual male voice.'},
            'male_2': {'languages': ['zh', 'en'], 'description': 'Deep, steady bilingual male voice.'},
        }
        for name in ['female', 'female_2', 'male', 'male_2']:
            rel = 'voices/' + name + '.f32'
            v = (root / rel).resolve()
            if not v.is_file():
                if name in ('female', 'male'):
                    raise ValueError('Missing/escaping voice ' + name)
                continue
            if not a.allow_external_assets and not v.is_relative_to(root):
                raise ValueError('Missing/escaping voice ' + name)
            entry = {'path': rel, 'sha256': sha(v), 'bytes': v.stat().st_size, **voice_meta[name]}
            for preview_rel in ('voices/' + name + '.wav', 'previews/' + name + '.wav'):
                pv = (root / preview_rel).resolve()
                if (a.allow_external_assets or pv.is_relative_to(root)) and pv.is_file():
                    entry['preview_audio'] = preview_rel
                    entry['preview_sha256'] = sha(pv)
                    break
            voices[name] = entry
        doc.update(default_voice='female', voices=voices)
    a.out.write_text(json.dumps(doc, indent=2) + '\n')
    print(str(a.out))
