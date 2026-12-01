package com.orient.ortts.demo;

import android.app.Activity;
import android.content.Context;

final class UiLang {
    private static final String PREF = "ui_settings";
    private static final String KEY = "lang";

    static boolean isEn(Context c) {
        return "en".equals(c.getSharedPreferences(PREF, 0).getString(KEY, "zh"));
    }

    static String tr(Context c, String zh, String en) {
        return isEn(c) ? en : zh;
    }

    static void toggle(Activity a) {
        String next = isEn(a) ? "zh" : "en";
        a.getSharedPreferences(PREF, 0).edit().putString(KEY, next).apply();
        a.recreate();
    }
}
