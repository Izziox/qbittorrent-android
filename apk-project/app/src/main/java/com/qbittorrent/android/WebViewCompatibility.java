package com.qbittorrent.android;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.os.Build;
import android.webkit.WebView;

/** Compatibility checks for the JavaScript syntax used by the bundled VueTorrent build. */
public final class WebViewCompatibility {

    // VueTorrent's current bundle contains optional chaining and nullish coalescing.
    // Chromium 80 is the first Android WebView release that parses both syntax forms.
    private static final int MIN_VUETORRENT_WEBVIEW_MAJOR = 80;

    private WebViewCompatibility() {
    }

    public static String getCurrentWebViewVersion(Context context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return null;
        }
        try {
            PackageInfo packageInfo = WebView.getCurrentWebViewPackage();
            return packageInfo == null ? null : packageInfo.versionName;
        } catch (RuntimeException ignored) {
            return null;
        }
    }

    public static boolean isVueTorrentUnsupported(Context context) {
        String version = getCurrentWebViewVersion(context);
        if (version == null || version.isEmpty()) {
            return false;
        }
        int end = 0;
        while (end < version.length() && Character.isDigit(version.charAt(end))) {
            end++;
        }
        if (end == 0) {
            return false;
        }
        try {
            return Integer.parseInt(version.substring(0, end)) < MIN_VUETORRENT_WEBVIEW_MAJOR;
        } catch (NumberFormatException ignored) {
            return false;
        }
    }

    public static String getVueTorrentWarning(Context context) {
        String version = getCurrentWebViewVersion(context);
        String versionText = version == null || version.isEmpty() ? "当前版本" : version;
        return "当前 Android WebView 版本为 " + versionText
                + "，无法解析 VueTorrent 使用的现代 JavaScript 语法（?? / ?.），"
                + "页面会出现“Unexpected token ?”错误。请切换为原版 WebUI，"
                + "或先更新 Android System WebView。";
    }
}
