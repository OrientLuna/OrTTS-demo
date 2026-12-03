"""Sentence-aware text chunking to keep each synthesis call safely within the engine frame limit."""
import re

DEFAULT_MAX_CHARS = 90
CHUNK_PAUSE_SAMPLES = 2880  # 120 ms at 24 kHz

_CLOSERS = "”’\"')）】）》」』"
_SENTENCE_END = set("。！？!?；;…")
_CLAUSE_END = set("，,、：:")
_PUNCT_ONLY_RE = re.compile(r"^[\s\W_]+$")


def _split_keeping_delim(text: str, delims: set[str]) -> list[str]:
    parts: list[str] = []
    start = 0
    n = len(text)
    i = 0
    while i < n:
        if text[i] in delims:
            end = i + 1
            while end < n and (text[end] in delims or text[end] in _CLOSERS):
                end += 1
            piece = text[start:end].strip()
            if piece:
                parts.append(piece)
            start = end
            i = end
        else:
            i += 1
    tail = text[start:].strip()
    if tail:
        parts.append(tail)
    return parts


def _hard_split(text: str, max_chars: int) -> list[str]:
    parts: list[str] = []
    remaining = text.strip()
    while len(remaining) > max_chars:
        cut = max_chars
        space = remaining.rfind(" ", max_chars // 2, max_chars + 1)
        if space > 0:
            cut = space
        piece = remaining[:cut].strip()
        if piece:
            parts.append(piece)
        remaining = remaining[cut:].strip()
    if remaining:
        parts.append(remaining)
    return parts


def _merge_pieces(pieces: list[str], max_chars: int) -> list[str]:
    chunks: list[str] = []
    current = ""
    for piece in pieces:
        if not piece:
            continue
        if _PUNCT_ONLY_RE.match(piece):
            if current:
                current += piece
            elif chunks:
                chunks[-1] += piece
            continue
        if not current:
            current = piece
        else:
            sep = " " if current[-1].isascii() and current[-1].isalnum() and piece[0].isascii() and piece[0].isalnum() else ""
            if len(current) + len(sep) + len(piece) <= max_chars:
                current = f"{current}{sep}{piece}"
            else:
                chunks.append(current)
                current = piece
    if current:
        chunks.append(current)
    return chunks


def split_text_chunks(text: str, max_chars: int = DEFAULT_MAX_CHARS) -> list[str]:
    """Split text along paragraph, sentence, and clause boundaries into <= max_chars chunks."""
    stripped = text.strip()
    if not stripped:
        return []
    if max_chars <= 0:
        return [stripped]
    normalized = stripped.replace("\r\n", "\n").replace("\r", "\n")
    paragraphs = [p.strip() for p in re.split(r"\n+", normalized) if p.strip()]
    if len(paragraphs) == 1 and len(paragraphs[0]) <= max_chars:
        return paragraphs

    chunks: list[str] = []
    for para in paragraphs:
        if len(para) <= max_chars:
            chunks.append(para)
            continue
        raw_pieces: list[str] = []
        for sentence in _split_keeping_delim(para, _SENTENCE_END):
            if len(sentence) <= max_chars:
                raw_pieces.append(sentence)
            else:
                for clause in _split_keeping_delim(sentence, _CLAUSE_END):
                    if len(clause) <= max_chars:
                        raw_pieces.append(clause)
                    else:
                        raw_pieces.extend(_hard_split(clause, max_chars))
        chunks.extend(_merge_pieces(raw_pieces, max_chars))
    return chunks or [stripped]
