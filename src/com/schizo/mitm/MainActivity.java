package com.schizo.mitm;

import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.JavascriptInterface;
import android.webkit.SslErrorHandler;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.net.http.SslError;
import android.view.View;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

public class MainActivity extends Activity {
    private static final Pattern SAFE_HOST = Pattern.compile("^[A-Za-z0-9._:-]+$");
    private static final Pattern SAFE_PKG = Pattern.compile("^[A-Za-z0-9._]+$");
    private static final java.util.List<String> ACTIONS = java.util.Arrays.asList(
            "start", "stop", "status", "doctor", "burp", "frida-start", "frida-stop",
            "frida-toggle", "ca-install", "ca-remove", "ca-toggle",
            "selinux-permissive", "selinux-enforcing", "selinux-toggle",
            "scan", "objection-attach", "hook-start", "hook-stop",
            "denylist-add", "denylist-remove", "app-info", "components",
            "permissions", "cert", "secrets", "strings", "network",
            "rootcheck", "logcat", "deeplinks", "pull-apk",
            "denylist-status", "frida-detect");
    private static final java.util.List<String> PACKAGE_ACTIONS = java.util.Arrays.asList(
            "start", "scan", "objection-attach", "hook-start", "denylist-add",
            "denylist-remove", "app-info", "components", "permissions", "cert",
            "secrets", "strings", "network", "logcat", "deeplinks", "pull-apk");
    private static final String[] SU_PATHS = {
            "/debug_ramdisk/su", "/system/bin/su", "/system/xbin/su", "/sbin/su"
    };

    private static volatile boolean SETTINGS_BLOCK_QUIC = true;
    private static volatile boolean SETTINGS_AUTO_START = true;

    private WebView webView;
    private final Object busy = new Object();
    private volatile Process running;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        Window w = getWindow();
        w.setStatusBarColor(Color.parseColor("#111118"));
        w.setNavigationBarColor(Color.parseColor("#111118"));

        webView = new WebView(this);
        webView.setBackgroundColor(Color.parseColor("#111118"));
        WebSettings s = webView.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(true);
        s.setAllowContentAccess(false);
        s.setAllowFileAccessFromFileURLs(false);
        s.setAllowUniversalAccessFromFileURLs(false);
        s.setJavaScriptCanOpenWindowsAutomatically(false);
        s.setSupportMultipleWindows(false);
        s.setSaveFormData(false);
        s.setSavePassword(false);
        s.setGeolocationEnabled(false);
        s.setMediaPlaybackRequiresUserGesture(true);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        if (android.os.Build.VERSION.SDK_INT >= 26) s.setSafeBrowsingEnabled(true);
        s.setSupportZoom(false);
        s.setBuiltInZoomControls(false);
        s.setDisplayZoomControls(false);
        s.setBlockNetworkLoads(true);
        WebView.setWebContentsDebuggingEnabled(false);
        webView.setOverScrollMode(View.OVER_SCROLL_NEVER);
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return !request.getUrl().toString().startsWith("file:///android_asset/");
            }
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, String url) {
                return url == null || !url.startsWith("file:///android_asset/");
            }
            @Override
            public void onReceivedSslError(WebView view, SslErrorHandler handler, SslError error) {
                handler.cancel();
            }
        });
        webView.addJavascriptInterface(new Bridge(), "Schizo");
        setContentView(webView);
        webView.loadUrl("file:///android_asset/index.html");
    }

    @Override
    protected void onPause() {
        super.onPause();
        if (webView != null) webView.onPause();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (webView != null) webView.onResume();
    }

    @Override
    protected void onDestroy() {
        if (webView != null) {
            webView.loadUrl("about:blank");
            webView.stopLoading();
            webView.destroy();
            webView = null;
        }
        super.onDestroy();
    }

    @Override
    public void onBackPressed() {
        if (webView != null && webView.canGoBack()) {
            webView.goBack();
        } else {
            super.onBackPressed();
        }
    }

    private class Bridge {
        @JavascriptInterface
        public String listPackages() {
            try {
                PackageManager pm = getPackageManager();
                List<ApplicationInfo> apps = pm.getInstalledApplications(0);
                List<JSONObject> out = new ArrayList<>();
                for (ApplicationInfo ai : apps) {
                    if (pm.getLaunchIntentForPackage(ai.packageName) == null) continue;
                    JSONObject o = new JSONObject();
                    o.put("pkg", ai.packageName);
                    o.put("label", ai.loadLabel(pm).toString());
                    o.put("system", (ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0);
                    out.add(o);
                }
                Collections.sort(out, new Comparator<JSONObject>() {
                    @Override
                    public int compare(JSONObject a, JSONObject b) {
                        return a.optString("label").compareToIgnoreCase(b.optString("label"));
                    }
                });
                JSONArray arr = new JSONArray();
                for (JSONObject o : out) arr.put(o);
                return arr.toString();
            } catch (Exception e) {
                return "[]";
            }
        }

        @JavascriptInterface
        public boolean hasRoot() {
            try {
                Process p = new ProcessBuilder(suBin(), "-c", "id")
                        .redirectErrorStream(true).start();
                String out = readAll(p.getInputStream(), 4000);
                p.waitFor(8, TimeUnit.SECONDS);
                return out.contains("uid=0");
            } catch (Exception e) {
                return false;
            }
        }

        @JavascriptInterface
        public String termuxUid() {
            try {
                ApplicationInfo ai = getPackageManager().getApplicationInfo("com.termux", 0);
                return String.valueOf(ai.uid);
            } catch (Exception e) {
                return "";
            }
        }

        @JavascriptInterface
        public void setSettings(String json) {
            try {
                JSONObject o = new JSONObject(json == null ? "{}" : json);
                SETTINGS_BLOCK_QUIC = o.optBoolean("blockQuic", true);
                SETTINGS_AUTO_START = o.optBoolean("autoStart", true);
            } catch (Exception ignored) {
            }
        }

        @JavascriptInterface
        public String deviceState() {
            try {
                String cmd = "echo SEL=$(getenforce); " +
                        "ss -tln 2>/dev/null | grep -q ':27042 ' && echo FRIDA=1 || echo FRIDA=0; " +
                        "ss -tln 2>/dev/null | grep -q ':12345 ' && echo RELAY=1 || echo RELAY=0; " +
                        "test -f /system/etc/security/cacerts/9a5ba575.0 && echo CA=1 || echo CA=0; " +
                        "id -u";
                Process p = new ProcessBuilder(suBin(), "-c", cmd)
                        .redirectErrorStream(true).start();
                String out = readAll(p.getInputStream(), 4000);
                p.waitFor(8, TimeUnit.SECONDS);
                JSONObject o = new JSONObject();
                String sel = "";
                int i = out.indexOf("SEL=");
                if (i >= 0) {
                    int j = out.indexOf('\n', i);
                    sel = out.substring(i + 4, j < 0 ? out.length() : j).trim();
                }
                o.put("selinux", sel);
                o.put("frida", out.contains("FRIDA=1"));
                o.put("relay", out.contains("RELAY=1"));
                o.put("ca", out.contains("CA=1"));
                return o.toString();
            } catch (Exception e) {
                return "{}";
            }
        }

        @JavascriptInterface
        public void runAction(final String action, String host, String port,
                              String csv, boolean updateTools) {
            synchronized (busy) {
                if (running != null && running.isAlive()) {
                    emitLog("[!] An action is already running. Use Stop to abort it.");
                    return;
                }
                if (!ACTIONS.contains(action)) {
                    emitLog("[x] Unknown action: " + action);
                    return;
                }

                String cleanHost = host == null ? "" : host.trim();
                String cleanPort = port == null ? "" : port.trim();
                if (action.equals("start")) {
                    if (!SAFE_HOST.matcher(cleanHost).matches()) {
                        emitLog("[x] Invalid Burp IP or hostname.");
                        return;
                    }
                    if (!cleanPort.matches("^[0-9]{1,5}$")) {
                        emitLog("[x] Invalid Burp port.");
                        return;
                    }
                }

                List<String> pkgs = new ArrayList<>();
                if (PACKAGE_ACTIONS.contains(action) && csv != null && !csv.isEmpty()) {
                    for (String raw : csv.split(",")) {
                        String pkg = raw.trim();
                        if (pkg.isEmpty()) continue;
                        if (!SAFE_PKG.matcher(pkg).matches()) {
                            emitLog("[x] Invalid package name: " + pkg);
                            return;
                        }
                        pkgs.add(pkg);
                    }
                }

                String script = extractAsset("mitm.sh");
                if (script == null) {
                    emitLog("[x] Bundled mitm.sh is missing.");
                    return;
                }
                String hook = extractAsset("nbl_bypass.js");
                String rootHook = extractAsset("root_bypass.js");
                try {
                    StringBuilder copy = new StringBuilder();
                    copy.append("mkdir -p /data/local/tmp/schizo && cp ").append(q(script))
                            .append(" /data/local/tmp/schizo/mitm.sh && chmod 755 /data/local/tmp/schizo/mitm.sh");
                    if (hook != null) {
                        copy.append(" && cp ").append(q(hook))
                                .append(" /data/local/tmp/schizo/nbl_bypass.js && chmod 644 /data/local/tmp/schizo/nbl_bypass.js");
                    }
                    if (rootHook != null) {
                        copy.append(" && cp ").append(q(rootHook))
                                .append(" /data/local/tmp/schizo/root_bypass.js && chmod 644 /data/local/tmp/schizo/root_bypass.js");
                    }
                    Process cp = new ProcessBuilder(suBin(), "-c", copy.toString())
                            .redirectErrorStream(true).start();
                    cp.waitFor(15, TimeUnit.SECONDS);
                } catch (Exception e) {
                    emitLog("[x] Could not stage scripts: " + e.getMessage());
                    return;
                }

                StringBuilder cmd = new StringBuilder();
                cmd.append("export PATH=/data/data/com.termux/files/usr/bin:$PATH; ");
                cmd.append("export LD_LIBRARY_PATH=/data/data/com.termux/files/usr/lib; ");
                cmd.append("export HOME=/data/data/com.termux/files/home; ");
                cmd.append("export PREFIX=/data/data/com.termux/files/usr; ");
                cmd.append("export TMPDIR=/data/data/com.termux/files/usr/tmp; ");
                cmd.append("export TMUX_TMPDIR=/data/data/com.termux/files/usr/tmp; ");
                cmd.append("export TERM=xterm-256color; ");
                cmd.append("export BURP_IP=").append(q(cleanHost)).append("; ");
                cmd.append("export BURP_PORT=").append(q(cleanPort)).append("; ");
                cmd.append("export UPDATE_TOOLS=").append(updateTools ? "1" : "0").append("; ");
                cmd.append("export BLOCK_QUIC=").append(SETTINGS_BLOCK_QUIC ? "1" : "0").append("; ");
                cmd.append("export AUTO_START_APPS=").append(SETTINGS_AUTO_START ? "1" : "0").append("; ");
                cmd.append("cd /data/local/tmp/schizo; ");
                cmd.append("bash mitm.sh ").append(action);
                for (String pkg : pkgs) {
                    cmd.append(" ").append(q(pkg));
                }

                String uid = termuxUid();
                ProcessBuilder pb = uid.isEmpty()
                        ? new ProcessBuilder(suBin(), "-c", cmd.toString())
                        : new ProcessBuilder(suBin(), uid, "-c", cmd.toString());
                pb.redirectErrorStream(true);
                final Process proc;
                try {
                    proc = pb.start();
                    running = proc;
                } catch (Exception e) {
                    emitLog("[x] Could not start root shell: " + e.getMessage());
                    return;
                }

                new Thread(new Runnable() {
                    @Override
                    public void run() {
                        int code = -1;
                        try {
                            BufferedReader r = new BufferedReader(
                                    new InputStreamReader(proc.getInputStream()));
                            String line;
                            while ((line = r.readLine()) != null) {
                                emitLog(stripAnsi(line));
                            }
                            code = proc.waitFor();
                        } catch (Exception e) {
                            emitLog("[x] " + e.getMessage());
                        } finally {
                            if (running == proc) running = null;
                            emitDone(code);
                        }
                    }
                }, "schizo-runner").start();
            }
        }

        @JavascriptInterface
        public void forceStop() {
            Process p = running;
            if (p != null) {
                try {
                    p.destroy();
                } catch (Exception ignored) {
                }
                running = null;
            }
            runAction("stop", "", "", "", false);
        }
    }

    private static String suBin() {
        for (String path : SU_PATHS) {
            File f = new File(path);
            if (f.exists() && f.canExecute()) return path;
        }
        return "su";
    }

    private String extractAsset(String name) {
        File f = new File(getFilesDir(), name);
        try (InputStream in = getAssets().open(name);
             OutputStream out = new FileOutputStream(f)) {
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
            return f.getAbsolutePath();
        } catch (Exception e) {
            return null;
        }
    }

    private void emitLog(String line) {
        if (webView == null) return;
        final String js = "window.onLog(" + JSONObject.quote(line) + ");";
        webView.post(new Runnable() {
            @Override
            public void run() {
                webView.evaluateJavascript(js, null);
            }
        });
    }

    private void emitDone(int code) {
        if (webView == null) return;
        final String js = "window.onDone(" + code + ");";
        webView.post(new Runnable() {
            @Override
            public void run() {
                webView.evaluateJavascript(js, null);
            }
        });
    }

    private static String readAll(InputStream in, int max) throws IOException {
        StringBuilder sb = new StringBuilder();
        BufferedReader r = new BufferedReader(new InputStreamReader(in));
        String line;
        while ((line = r.readLine()) != null && sb.length() < max) {
            sb.append(line).append('\n');
        }
        return sb.toString();
    }

    private static String q(String s) {
        return "'" + s.replace("'", "'\\''") + "'";
    }

    private static String stripAnsi(String s) {
        return s.replaceAll("\\u001B\\[[;\\d]*m", "");
    }
}
