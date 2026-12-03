package com.orient.ortts.demo;

import java.util.List;

public class TextChunkerTest {
 public static void main(String[] args) {
  String shortText = "你好，世界。";
  List<String> single = TextChunker.split(shortText, 90);
  check(single.size() == 1 && single.get(0).equals(shortText));

  String para = "沉痛通知，巴菲特不幸离世。根据遗嘱，我被指定为秘密继承人，今天需要前往遗产继承公证仪式。目前尚缺50元路费。若你愿意提供这笔过桥资金，待遗产交割完成后，我将无偿赠予你伯克希尔5%的股份，并授予你终身股东大会出席资格。机会只留给有远见的价值投资者 机不可失。";
  String doublePara = para + "\n" + para;
  List<String> chunks = TextChunker.split(doublePara, 90);
  check(chunks.size() >= 4);
  for (String c : chunks) {
   check(!c.isEmpty() && c.length() <= 90);
  }

  String english = "First short sentence. Second short sentence! Third sentence here, with extra clause, and another one to push over ninety characters total easily.";
  List<String> enChunks = TextChunker.split(english, 90);
  check(enChunks.size() >= 2);
  for (String c : enChunks) {
   check(!c.isEmpty() && c.length() <= 90);
  }

  String noPunct = "a".repeat(205);
  List<String> hard = TextChunker.split(noPunct, 90);
  check(hard.size() == 3 && hard.get(0).length() == 90 && hard.get(1).length() == 90 && hard.get(2).length() == 25);

  System.out.println("TEXT_CHUNKER_PASS");
 }

 private static void check(boolean ok) {
  if (!ok) throw new AssertionError("TextChunkerTest assertion failed");
 }
}
