package com.orient.ortts.demo;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

public final class TextChunker {
 public static final int DEFAULT_MAX_CHARS = 90;
 public static final int CHUNK_PAUSE_SAMPLES = 2880; // 120 ms at 24 kHz

 private static final String CLOSERS = "”’\"')）】）》」』";
 private static final String SENTENCE_DELIMS = "。！？!?；;…";
 private static final String CLAUSE_DELIMS = "，,、：:";
 private static final Pattern PUNCT_ONLY = Pattern.compile("^[\\s\\p{P}\\p{S}_]+$");

 private TextChunker() {}

 public static List<String> split(String text) {
  return split(text, DEFAULT_MAX_CHARS);
 }

 public static List<String> split(String text, int maxChars) {
  List<String> out = new ArrayList<>();
  if (text == null) return out;
  String stripped = text.trim();
  if (stripped.isEmpty()) return out;
  if (maxChars <= 0) {
   out.add(stripped);
   return out;
  }
  String normalized = stripped.replace("\r\n", "\n").replace('\r', '\n');
  String[] rawParagraphs = normalized.split("\n+");
  List<String> paragraphs = new ArrayList<>();
  for (String p : rawParagraphs) {
   String t = p.trim();
   if (!t.isEmpty()) paragraphs.add(t);
  }
  if (paragraphs.size() == 1 && paragraphs.get(0).length() <= maxChars) {
   return paragraphs;
  }
  for (String para : paragraphs) {
   if (para.length() <= maxChars) {
    out.add(para);
    continue;
   }
   List<String> rawPieces = new ArrayList<>();
   for (String sentence : splitKeepingDelim(para, SENTENCE_DELIMS)) {
    if (sentence.length() <= maxChars) {
     rawPieces.add(sentence);
    } else {
     for (String clause : splitKeepingDelim(sentence, CLAUSE_DELIMS)) {
      if (clause.length() <= maxChars) {
       rawPieces.add(clause);
      } else {
       rawPieces.addAll(hardSplit(clause, maxChars));
      }
     }
    }
   }
   out.addAll(mergePieces(rawPieces, maxChars));
  }
  if (out.isEmpty()) out.add(stripped);
  return out;
 }

 private static List<String> splitKeepingDelim(String text, String delims) {
  List<String> parts = new ArrayList<>();
  int start = 0;
  int n = text.length();
  int i = 0;
  while (i < n) {
   if (delims.indexOf(text.charAt(i)) >= 0) {
    int end = i + 1;
    while (end < n && (delims.indexOf(text.charAt(end)) >= 0 || CLOSERS.indexOf(text.charAt(end)) >= 0)) {
     end++;
    }
    String piece = text.substring(start, end).trim();
    if (!piece.isEmpty()) parts.add(piece);
    start = end;
    i = end;
   } else {
    i++;
   }
  }
  String tail = text.substring(start).trim();
  if (!tail.isEmpty()) parts.add(tail);
  return parts;
 }

 private static List<String> hardSplit(String text, int maxChars) {
  List<String> parts = new ArrayList<>();
  String remaining = text.trim();
  while (remaining.length() > maxChars) {
   int cut = maxChars;
   int space = remaining.lastIndexOf(' ', maxChars);
   if (space >= maxChars / 2) cut = space;
   String piece = remaining.substring(0, cut).trim();
   if (!piece.isEmpty()) parts.add(piece);
   remaining = remaining.substring(cut).trim();
  }
  if (!remaining.isEmpty()) parts.add(remaining);
  return parts;
 }

 private static List<String> mergePieces(List<String> pieces, int maxChars) {
  List<String> chunks = new ArrayList<>();
  String current = "";
  for (String piece : pieces) {
   if (piece.isEmpty()) continue;
   if (PUNCT_ONLY.matcher(piece).matches()) {
    if (!current.isEmpty()) current += piece;
    else if (!chunks.isEmpty()) chunks.set(chunks.size() - 1, chunks.get(chunks.size() - 1) + piece);
    continue;
   }
   if (current.isEmpty()) {
    current = piece;
   } else {
    char prev = current.charAt(current.length() - 1);
    char next = piece.charAt(0);
    String sep = (prev < 128 && Character.isLetterOrDigit(prev) && next < 128 && Character.isLetterOrDigit(next)) ? " " : "";
    if (current.length() + sep.length() + piece.length() <= maxChars) {
     current = current + sep + piece;
    } else {
     chunks.add(current);
     current = piece;
    }
   }
  }
  if (!current.isEmpty()) chunks.add(current);
  return chunks;
 }
}
