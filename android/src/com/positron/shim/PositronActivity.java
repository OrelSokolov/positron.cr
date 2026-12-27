// PositronActivity — the whole native UI shim of an Android Positron
// app (positron-architecture.md §7: "Kotlin Shim, 80 строк", minus
// gradle/Kotlin: plain java so javac+d8 suffice, like the perevodilka
// APK pipeline). The Activity is passive: it owns the WebView, forwards
// OS events to the Crystal host through the C shim and executes the
// commands Crystal sends back through PositronBridge. All application
// state and logic live in the Crystal .so (libpositron_android.so).
package com.positron.shim;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ActivityNotFoundException;
import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.database.Cursor;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.net.ConnectivityManager;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Bundle;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.util.Base64;
import android.util.DisplayMetrics;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.EditText;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.HashMap;
import java.util.Locale;

public class PositronActivity extends Activity {
    public static final String ASSET_HOST = "app.positron.local";
    public static final String ASSET_ORIGIN = "https://" + ASSET_HOST + "/";

    // SAF request codes carry the AsyncBridge seq (Crystal side) so
    // onActivityResult can address the right continuation.
    private static final int REQ_SAF_BASE = 0x1000;
    private static final int REQ_PERMISSIONS = 2001;
    private static final int SAF_OPEN = 1;
    private static final int SAF_CREATE = 2;
    private static final int SAF_TREE = 3;
    private static final String NOTIFICATION_CHANNEL = "positron";
    public static final String NOTIFICATION_CLICK_ACTION =
            "com.positron.shim.NOTIFICATION_CLICK";

    private WebView webView;
    private PositronBridge bridge;

    // Staged content for a pending ACTION_CREATE_DOCUMENT roundtrip,
    // keyed by seq — written to the picked URI in onActivityResult.
    private final HashMap<Integer, String> pendingSaveContent = new HashMap<>();

    // The kind (SAF_*) of each pending picker roundtrip, keyed by seq —
    // onActivityResult needs it to tell a tree pick (URI as-is) from an
    // open pick (copy into the cache dir).
    private final HashMap<Integer, Integer> pendingSafKinds = new HashMap<>();

    // ==== Native entry points (android/positron_shim.c) ====
    private native void nativeInit(Object activity, Object webView, Object bridge);
    private native void nativePostMessage(String json);
    private native void nativeEvent(String name, String payload);
    private native void nativeStop();
    private native byte[] nativeAsset(String path);
    private native String nativeAssetMime(String path);
    // Streaming scheme responses: probe a path, then pull chunks from
    // the host-side stream queue (see the shim's streaming section).
    private static native String nativeStreamStart(String path);
    private static native int nativeStreamRead(long id, byte[] buf, int off, int len);
    private static native void nativeStreamClose(long id);

    static {
        System.loadLibrary("positron_android");
    }

    // ==== OS entry points ====
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        webView = new WebView(this);
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        // Devtools on debuggable builds (POSITRON_DEV analogue).
        if ((getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
            WebView.setWebContentsDebuggingEnabled(true);
        }

        webView.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                return interceptAsset(request.getUrl());
            }

            @SuppressWarnings("deprecation")
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, String url) {
                return interceptAsset(Uri.parse(url));
            }
        });

        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public void onPermissionRequest(final PermissionRequest request) {
                // Same parity as the desktop adapters: WebView
                // permission requests (getUserMedia, ...) are granted
                // and broadcast; the app can still veto in JS/ Crystal.
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        request.grant(request.getResources());
                    }
                });
            }
        });

        // The JS bridge object lands in window.PositronBridge before
        // any page loads — exactly the name the Positron JS facade
        // calls (`window.PositronBridge.postMessage(json)`).
        bridge = new PositronBridge();
        webView.addJavascriptInterface(bridge, "PositronBridge");

        // Notification taps/buttons arrive as broadcasts while this
        // process lives (registered here, not in the manifest — the
        // Crystal host cannot reboot in a reused process anyway).
        IntentFilter clickFilter =
                new IntentFilter(NOTIFICATION_CLICK_ACTION);
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(notificationReceiver, clickFilter,
                    Context.RECEIVER_NOT_EXPORTED);
        } else {
            registerReceiver(notificationReceiver, clickFilter);
        }

        setContentView(webView);

        // Hand control to the Crystal host (boots its own thread).
        nativeInit(this, webView, bridge);

        // Cold-start deep link, if any.
        Uri data = getIntent() != null ? getIntent().getData() : null;
        if (data != null) {
            nativeEvent("deep_link", "{\"url\":" + jsonEscape(data.toString()) + "}");
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        nativeEvent("lifecycle", "{\"state\":\"resume\"}");
    }

    @Override
    protected void onPause() {
        super.onPause();
        nativeEvent("lifecycle", "{\"state\":\"pause\"}");
    }

    @Override
    protected void onDestroy() {
        nativeEvent("lifecycle", "{\"state\":\"destroy\"}");
        nativeStop();
        super.onDestroy();
        // The Crystal runtime cannot reboot inside a reused process;
        // keep the lifecycle honest and exit with the Activity.
        if (isFinishing()) {
            System.exit(0);
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        Uri data = intent != null ? intent.getData() : null;
        if (data != null) {
            nativeEvent("deep_link", "{\"url\":" + jsonEscape(data.toString()) + "}");
        }
    }

    @Override
    public void onBackPressed() {
        // Web history first (SPA back navigation), Activity exit after.
        if (webView.canGoBack()) {
            webView.goBack();
        } else {
            super.onBackPressed();
        }
    }

    // ==== SAF picker results (ACTION_OPEN/CREATE_DOCUMENT) ====

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode >= REQ_SAF_BASE && requestCode < REQ_PERMISSIONS) {
            handleSafResult(requestCode - REQ_SAF_BASE, resultCode, data);
            return;
        }
        super.onActivityResult(requestCode, resultCode, data);
    }

    private void handleSafResult(int seq, int resultCode, Intent data) {
        String content = pendingSaveContent.remove(seq);
        Integer kindBoxed = pendingSafKinds.remove(seq);
        int kind = kindBoxed != null ? kindBoxed : 0;
        Uri uri = (resultCode == RESULT_OK && data != null) ? data.getData() : null;
        if (uri == null) {
            nativeEvent("saf_result", "{\"seq\":" + seq + ",\"canceled\":true}");
            return;
        }
        try {
            if (kind == SAF_TREE) {
                // The tree pick: keep the grant alive beyond the reboot
                // and hand the raw tree URI to the storage plugin.
                try {
                    getContentResolver().takePersistableUriPermission(uri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION
                                    | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                } catch (SecurityException e) {
                    // Some providers refuse persistable grants — the
                    // session-scoped grant still works until reboot.
                }
                nativeEvent("saf_result", "{\"seq\":" + seq
                        + ",\"path\":" + jsonEscape(uri.toString()) + "}");
                return;
            }
            if (content != null) {
                // ACTION_CREATE_DOCUMENT: the adapter stages the payload,
                // the OS picked the destination — write it now.
                OutputStream out = getContentResolver().openOutputStream(uri);
                if (out == null) {
                    nativeEvent("saf_result", "{\"seq\":" + seq + ",\"canceled\":true}");
                    return;
                }
                try {
                    out.write(content.getBytes("UTF-8"));
                } finally {
                    out.close();
                }
                nativeEvent("saf_result", "{\"seq\":" + seq
                        + ",\"path\":" + jsonEscape(uri.toString()) + "}");
            } else {
                // ACTION_OPEN_DOCUMENT: copy the pick into the cache dir
                // so the Crystal side gets a plain readable path (the
                // content:// URI itself would not survive File.read).
                File dest = new File(getCacheDir(),
                        "saf-" + seq + "-" + safeFileName(uri));
                InputStream in = getContentResolver().openInputStream(uri);
                if (in == null) {
                    nativeEvent("saf_result", "{\"seq\":" + seq + ",\"canceled\":true}");
                    return;
                }
                try {
                    copyStream(in, new FileOutputStream(dest));
                } finally {
                    in.close();
                }
                nativeEvent("saf_result", "{\"seq\":" + seq
                        + ",\"path\":" + jsonEscape(dest.getAbsolutePath()) + "}");
            }
        } catch (Exception e) {
            nativeEvent("saf_result", "{\"seq\":" + seq
                    + ",\"error\":" + jsonEscape(String.valueOf(e.getMessage())) + "}");
        }
    }

    // ==== Runtime permission results ====

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions,
                                           int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode != REQ_PERMISSIONS || permissions.length == 0) return;
        String permission = permissions[0];
        boolean granted = grantResults.length > 0
                && grantResults[0] == PackageManager.PERMISSION_GRANTED;
        // POST_NOTIFICATIONS arrives as the OS name; the frontend knows
        // it as "notifications".
        if (Manifest.permission.POST_NOTIFICATIONS.equals(permission)) {
            permission = "notifications";
        }
        nativeEvent("permission_result", "{\"permission\":"
                + jsonEscape(permission) + ",\"granted\":" + granted + "}");
    }

    // ==== Shared helpers ====

    private final BroadcastReceiver notificationReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            String id = intent.getStringExtra("id");
            String action = intent.getStringExtra("action");
            if (id == null) return;
            nativeEvent("notification_click", "{\"id\":" + jsonEscape(id)
                    + (action != null ? ",\"action\":" + jsonEscape(action) : "") + "}");
            // Bring the app forward — the notification tap is an app
            // open, the event above lets the frontend react to it.
            Intent launch = new Intent(context, PositronActivity.class);
            launch.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            context.startActivity(launch);
        }
    };

    private static String safeFileName(Uri uri) {
        String last = uri.getLastPathSegment();
        if (last == null || last.isEmpty()) return "pick";
        String name = last.replaceAll("[/\\\\:]", "_");
        int dot = name.lastIndexOf('.');
        String base = dot > 0 ? name.substring(0, dot) : name;
        String ext = dot > 0 ? name.substring(dot) : "";
        return (base.length() > 32 ? base.substring(0, 32) : base) + ext;
    }

    private static void copyStream(InputStream in, OutputStream out) throws Exception {
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        out.close();
    }

    // Embedded assets are served from the virtual HTTPS host (mobile
    // WebViews reject custom URI schemes — the WebView2 trick).
    private WebResourceResponse interceptAsset(Uri url) {
        if (url == null || !ASSET_HOST.equals(url.getHost())) {
            return null;
        }
        String path = url.getPath();
        // Streaming responses first: the host answers the probe with
        // "<streamId>:<mime>" and serves the body chunk-by-chunk from
        // its native queue; fetch() gets a ReadableStream on the JS
        // side. NULL → ordinary one-shot asset, the byte path below.
        String streamInfo = nativeStreamStart(path);
        if (streamInfo != null) {
            int colon = streamInfo.indexOf(':');
            long streamId = Long.parseLong(streamInfo.substring(0, colon));
            String mime = streamInfo.substring(colon + 1);
            String encoding = null;
            if (mime == null || mime.isEmpty()) {
                mime = "application/octet-stream";
            } else {
                int semi = mime.indexOf(';');
                if (semi >= 0) {
                    encoding = mime.substring(semi + 1)
                            .replace("charset=", "").trim();
                    mime = mime.substring(0, semi).trim();
                }
            }
            return new WebResourceResponse(mime, encoding, new PositronStream(streamId));
        }
        byte[] bytes = nativeAsset(path);
        if (bytes == null) {
            return new WebResourceResponse("text/plain", "utf-8", 404, "Not Found",
                    java.util.Collections.<String, String>emptyMap(),
                    new ByteArrayInputStream(new byte[0]));
        }
        String mime = nativeAssetMime(path);
        // Chromium wants the bare MIME token with the encoding as a
        // separate constructor param — a "type; charset=..." compound is
        // not parsed and the page renders as plain text.
        String encoding = null;
        if (mime == null) {
            mime = "application/octet-stream";
        } else {
            int semi = mime.indexOf(';');
            if (semi >= 0) {
                encoding = mime.substring(semi + 1)
                        .replace("charset=", "").trim();
                mime = mime.substring(0, semi).trim();
            }
        }
        return new WebResourceResponse(mime, encoding, new ByteArrayInputStream(bytes));
    }

    /**
     * Response body for a streaming scheme response: blocks on the
     * shim's per-stream queue (a WebView IO thread — safe to block,
     * it never touches Crystal). Chromium always closes the stream,
     * which frees the native side.
     */
    static final class PositronStream extends InputStream {
        private final long id;
        private boolean closed = false;

        PositronStream(long id) {
            this.id = id;
        }

        @Override
        public int read() throws java.io.IOException {
            byte[] one = new byte[1];
            int n = read(one, 0, 1);
            return n > 0 ? (one[0] & 0xff) : -1;
        }

        @Override
        public int read(byte[] b, int off, int len) throws java.io.IOException {
            if (len <= 0) return 0;
            int n = nativeStreamRead(id, b, off, len);
            if (n == -2) throw new java.io.IOException("scheme stream failed on the host side");
            if (n == -3) throw new java.io.IOException("scheme stream was closed");
            return n; // -1 = end of body
        }

        @Override
        public void close() {
            if (!closed) {
                closed = true;
                nativeStreamClose(id);
            }
        }
    }

    static String jsonEscape(String s) {
        StringBuilder b = new StringBuilder("\"");
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': b.append("\\\""); break;
                case '\\': b.append("\\\\"); break;
                case '\n': b.append("\\n"); break;
                case '\r': b.append("\\r"); break;
                case '\t': b.append("\\t"); break;
                default:
                    if (c < 0x20) {
                        b.append(String.format(Locale.US, "\\u%04x", (int) c));
                    } else {
                        b.append(c);
                    }
            }
        }
        return b.append('"').toString();
    }

    /**
     * Passive executor: every method here is called FROM Crystal
     * through JNI (adapters/android/jni.cr) or by the WebView bridge,
     * never the other way around. UI work marshals to the UI thread.
     */
    public class PositronBridge {

        // ==== WebView driving (from Crystal) ====

        @JavascriptInterface
        public String postMessage(String json) {
            // JS → Crystal. Async like on desktop: resolves come back
            // through evalJs calling window.__positronResolve.
            nativePostMessage(json);
            return "";
        }

        public void evalJs(final String script) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    webView.evaluateJavascript(script, null);
                }
            });
        }

        public void loadHtml(final String html, final String baseUrl) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    webView.loadDataWithBaseURL(baseUrl, html, "text/html", "utf-8", null);
                }
            });
        }

        public void loadUrl(final String url) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    webView.loadUrl(url);
                }
            });
        }

        public void showWebview() {
            // The WebView is the content view; visibility is managed by
            // the Activity lifecycle.
        }

        public void hideWebview() {
        }

        public void finishApp() {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    finish();
                }
            });
        }

        // ==== Plugin executors (from Crystal) ====

        public boolean writeClipboardText(String text) {
            ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            cm.setPrimaryClip(ClipData.newPlainText("positron", text));
            return true;
        }

        public String readClipboardText() {
            ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            ClipData clip = cm.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) return null;
            CharSequence text = clip.getItemAt(0).coerceToText(PositronActivity.this);
            return text != null ? text.toString() : null;
        }

        public boolean clipboardHasText() {
            ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            return cm.hasPrimaryClip() && cm.getPrimaryClipDescription().hasMimeType(
                    "text/plain");
        }

        public String uiTheme() {
            int mask = getResources().getConfiguration().uiMode
                    & Configuration.UI_MODE_NIGHT_MASK;
            return mask == Configuration.UI_MODE_NIGHT_YES ? "dark" : "light";
        }

        public String displayInfo() {
            DisplayMetrics m = getResources().getDisplayMetrics();
            double x = Math.pow(m.widthPixels / m.xdpi, 2);
            double y = Math.pow(m.heightPixels / m.ydpi, 2);
            double diagonal = Math.sqrt(x + y);
            boolean landscape = m.widthPixels > m.heightPixels;
            return "{\"width\":" + m.widthPixels
                    + ",\"height\":" + m.heightPixels
                    + ",\"dpi\":" + m.densityDpi
                    + ",\"scale\":" + m.density
                    + ",\"diagonal\":" + String.format(Locale.US, "%.1f", diagonal)
                    + ",\"orientation\":\"" + (landscape ? "landscape" : "portrait") + "\"}";
        }

        public String prefGet(String key, String defaultValue) {
            SharedPreferences prefs = getSharedPreferences("positron", MODE_PRIVATE);
            return prefs.getString(key, defaultValue);
        }

        public String prefAll() {
            SharedPreferences prefs = getSharedPreferences("positron", MODE_PRIVATE);
            StringBuilder b = new StringBuilder("{");
            boolean first = true;
            for (java.util.Map.Entry<String, ?> e : prefs.getAll().entrySet()) {
                if (!first) b.append(',');
                first = false;
                b.append(jsonEscape(e.getKey())).append(':')
                        .append(jsonEscape(String.valueOf(e.getValue())));
            }
            return b.append('}').toString();
        }

        public boolean prefSet(String key, String value) {
            getSharedPreferences("positron", MODE_PRIVATE)
                    .edit().putString(key, value).apply();
            return true;
        }

        public boolean prefRemove(String key) {
            getSharedPreferences("positron", MODE_PRIVATE).edit().remove(key).apply();
            return true;
        }

        public boolean prefClear() {
            getSharedPreferences("positron", MODE_PRIVATE).edit().clear().apply();
            return true;
        }

        // ==== Plugin executors: file pickers, dialogs, notifications,
        // permissions (from Crystal through the JNI bridge). Results of
        // the async ones come back as saf_result / dialog_result /
        // permission_result events. ====

        /**
         * Start a SAF picker roundtrip. kind: 1 = open (the pick is
         * copied into the cache dir, the result path is readable),
         * 2 = create (`content` is staged and written to the picked
         * destination; the result path is the content:// URI),
         * 3 = tree (ACTION_OPEN_DOCUMENT_TREE: the result is the raw
         * tree content:// URI with a persistable grant taken — the
         * storage plugin turns it into a root handle).
         */
        public boolean safStart(int seq, int kind, String mime,
                                String defaultName, String content) {
            Intent intent;
            if (kind == SAF_CREATE) {
                intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType(mime == null || mime.isEmpty() ? "*/*" : mime);
                if (defaultName != null && !defaultName.isEmpty()) {
                    intent.putExtra(Intent.EXTRA_TITLE, defaultName);
                }
            } else if (kind == SAF_TREE) {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
                intent.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        | Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            } else {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType(mime == null || mime.isEmpty() ? "*/*" : mime);
            }
            final Intent finalIntent = intent;
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    if (kind == SAF_CREATE && content != null) {
                        pendingSaveContent.put(seq, content);
                    }
                    pendingSafKinds.put(seq, kind);
                    try {
                        startActivityForResult(finalIntent, REQ_SAF_BASE + seq);
                    } catch (ActivityNotFoundException e) {
                        pendingSaveContent.remove(seq);
                        pendingSafKinds.remove(seq);
                        nativeEvent("saf_result",
                                "{\"seq\":" + seq + ",\"canceled\":true}");
                    }
                }
            });
            return true;
        }

        // AlertDialog levels: 0 info, 1 warning, 2 error, 3 question.
        public void msgbox(final int level, final String title, final String message) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    int icon = level == 1 ? android.R.drawable.ic_dialog_alert
                            : android.R.drawable.ic_dialog_info;
                    new AlertDialog.Builder(PositronActivity.this)
                            .setTitle(title)
                            .setMessage(message)
                            .setIcon(icon)
                            .setPositiveButton(android.R.string.ok, null)
                            .show();
                }
            });
        }

        /** Yes/no box; the answer arrives as a dialog_result event. */
        public void confirmAsk(final int seq, final String title, final String message) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    new AlertDialog.Builder(PositronActivity.this)
                            .setTitle(title)
                            .setMessage(message)
                            .setPositiveButton(android.R.string.yes,
                                    new android.content.DialogInterface.OnClickListener() {
                                        public void onClick(android.content.DialogInterface d, int w) {
                                            nativeEvent("dialog_result",
                                                    "{\"seq\":" + seq + ",\"ok\":true}");
                                        }
                                    })
                            .setNegativeButton(android.R.string.no,
                                    new android.content.DialogInterface.OnClickListener() {
                                        public void onClick(android.content.DialogInterface d, int w) {
                                            nativeEvent("dialog_result",
                                                    "{\"seq\":" + seq + ",\"ok\":false}");
                                        }
                                    })
                            .setOnCancelListener(
                                    new android.content.DialogInterface.OnCancelListener() {
                                        public void onCancel(android.content.DialogInterface d) {
                                            nativeEvent("dialog_result",
                                                    "{\"seq\":" + seq + ",\"ok\":false}");
                                        }
                                    })
                            .show();
                }
            });
        }

        /** Text input box; the answer arrives as a dialog_result event. */
        public void promptAsk(final int seq, final String title, final String message,
                              final String defaultText) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    final EditText input = new EditText(PositronActivity.this);
                    input.setText(defaultText);
                    new AlertDialog.Builder(PositronActivity.this)
                            .setTitle(title)
                            .setMessage(message)
                            .setView(input)
                            .setPositiveButton(android.R.string.ok,
                                    new android.content.DialogInterface.OnClickListener() {
                                        public void onClick(android.content.DialogInterface d, int w) {
                                            nativeEvent("dialog_result", "{\"seq\":" + seq
                                                    + ",\"value\":" + jsonEscape(
                                                            input.getText().toString()) + "}");
                                        }
                                    })
                            .setNegativeButton(android.R.string.cancel,
                                    new android.content.DialogInterface.OnClickListener() {
                                        public void onClick(android.content.DialogInterface d, int w) {
                                            nativeEvent("dialog_result",
                                                    "{\"seq\":" + seq + ",\"canceled\":true}");
                                        }
                                    })
                            .show();
                }
            });
        }

        /** Post a notification; actionsJson is [{"id","title"},…]. */
        public boolean notify(final String id, final String title, final String body,
                              final String actionsJson) {
            NotificationManager nm = (NotificationManager)
                    getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return false;
            // API 33+: without POST_NOTIFICATIONS the system drops the
            // notification silently — ask once, never fail the call.
            if (Build.VERSION.SDK_INT >= 33 && !nm.areNotificationsEnabled()) {
                requestNotificationsPermission();
                return false;
            }
            if (Build.VERSION.SDK_INT >= 26
                    && nm.getNotificationChannel(NOTIFICATION_CHANNEL) == null) {
                nm.createNotificationChannel(new NotificationChannel(
                        NOTIFICATION_CHANNEL, "Positron",
                        NotificationManager.IMPORTANCE_DEFAULT));
            }
            int icon = getApplicationInfo().icon;
            int flags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
            Intent click = new Intent(NOTIFICATION_CLICK_ACTION);
            click.setPackage(getPackageName());
            click.putExtra("id", id);
            PendingIntent clickPi = PendingIntent.getBroadcast(
                    PositronActivity.this, id.hashCode(), click, flags);

            Notification.Builder builder = Build.VERSION.SDK_INT >= 26
                    ? new Notification.Builder(PositronActivity.this, NOTIFICATION_CHANNEL)
                    : new Notification.Builder(PositronActivity.this);
            builder.setSmallIcon(icon)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setAutoCancel(true)
                    .setContentIntent(clickPi);
            if (actionsJson != null && !actionsJson.isEmpty()) {
                try {
                    org.json.JSONArray actions = new org.json.JSONArray(actionsJson);
                    for (int i = 0; i < actions.length(); i++) {
                        org.json.JSONObject a = actions.getJSONObject(i);
                        String actionId = a.optString("id", "");
                        String label = a.optString("title", "");
                        if (actionId.isEmpty() || label.isEmpty()) continue;
                        Intent ai = new Intent(NOTIFICATION_CLICK_ACTION);
                        ai.setPackage(getPackageName());
                        ai.putExtra("id", id);
                        ai.putExtra("action", actionId);
                        PendingIntent pi = PendingIntent.getBroadcast(
                                PositronActivity.this,
                                (id + "#" + actionId).hashCode(), ai, flags);
                        builder.addAction(new Notification.Action.Builder(
                                icon, label, pi).build());
                    }
                } catch (org.json.JSONException e) {
                    // Malformed actions — post without buttons.
                }
            }
            nm.notify(id, 0, builder.build());
            return true;
        }

        public boolean clearNotification(String id) {
            NotificationManager nm = (NotificationManager)
                    getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return false;
            nm.cancel(id, 0);
            return true;
        }

        public boolean notificationsEnabled() {
            NotificationManager nm = (NotificationManager)
                    getSystemService(Context.NOTIFICATION_SERVICE);
            return nm != null && nm.areNotificationsEnabled();
        }

        /** Ask for POST_NOTIFICATIONS (API 33+); result event follows. */
        public boolean requestNotificationsPermission() {
            if (Build.VERSION.SDK_INT < 33) return true;
            NotificationManager nm = (NotificationManager)
                    getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm != null && nm.areNotificationsEnabled()) return true;
            return requestOsPermission("notifications");
        }

        // Map frontend permission names to OS permissions. Returns null
        // for names that need no runtime permission ("clipboard",
        // "files" — SAF needs none) and "" for unsupported ones.
        private String osPermissionFor(String name) {
            if (name == null) return "";
            if (name.equals("camera")) return Manifest.permission.CAMERA;
            if (name.equals("microphone")) return Manifest.permission.RECORD_AUDIO;
            if (name.equals("location")) return Manifest.permission.ACCESS_FINE_LOCATION;
            if (name.equals("notifications")) return Manifest.permission.POST_NOTIFICATIONS;
            if (name.equals("clipboard") || name.equals("files")) return null;
            return "";
        }

        /** "granted" | "prompt" | "denied" for a frontend permission name. */
        public String checkOsPermission(String name) {
            if (name != null && name.equals("notifications")) {
                NotificationManager nm = (NotificationManager)
                        getSystemService(Context.NOTIFICATION_SERVICE);
                boolean enabled = nm == null || Build.VERSION.SDK_INT < 33
                        || nm.areNotificationsEnabled();
                return enabled ? "granted" : "prompt";
            }
            String perm = osPermissionFor(name);
            if (perm == null) return "granted";
            if (perm.isEmpty()) return "denied";
            int state = checkSelfPermission(perm);
            return state == PackageManager.PERMISSION_GRANTED ? "granted" : "prompt";
        }

        /** Fire the OS permission dialog; result event follows. */
        public boolean requestOsPermission(final String name) {
            String state = checkOsPermission(name);
            if (!state.equals("prompt")) return state.equals("granted");
            final String perm = osPermissionFor(name);
            if (perm == null || perm.isEmpty()) return false;
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    // Activity#requestPermissions (API 23+) — no
                    // androidx in this pipeline.
                    requestPermissions(new String[]{perm}, REQ_PERMISSIONS);
                }
            });
            return false;
        }

        // ==== Plugin executors: shell / wake lock / haptics / network /
        // share / user dirs (sysports parity surface, from Crystal) ====

        /**
         * ACTION_VIEW for a http/https URL — the default browser.
         * False when no handler exists (the URL never leaves the app).
         */
        public boolean openUrl(final String url) {
            final Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    try {
                        startActivity(intent);
                    } catch (ActivityNotFoundException e) {
                        // dropped — the boolean answer is computed below
                    }
                }
            });
            return getPackageManager().queryIntentActivities(intent, 0).size() > 0;
        }

        /**
         * ACTION_VIEW on a SAF folder document uri (the tree-scoped
         * grant is already ours — no FileProvider). Real paths are
         * unviewable (app dirs are closed to the file manager since
         * Android 11) and return false.
         */
        public boolean viewDir(final String uri) {
            try {
                final Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(uri));
                intent.setType(android.provider.DocumentsContract.Document.MIME_TYPE_DIR);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                if (getPackageManager().queryIntentActivities(intent, 0).isEmpty()) {
                    return false;
                }
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        try { startActivity(intent); } catch (Exception e) { /* refused */ }
                    }
                });
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        /**
         * ACTION_VIEW with the MIME type the ContentResolver reports
         * for a content:// document uri (a SAF file pick), the read
         * grant forwarded to the viewer. Real paths are unlaunchable
         * (file:// URIs are FileUriExposedException) and return
         * false.
         */
        public boolean viewFile(final String uri) {
            try {
                android.net.Uri parsed = Uri.parse(uri);
                String mime = getContentResolver().getType(parsed);
                if (mime == null) mime = "application/octet-stream";
                final Intent intent = new Intent(Intent.ACTION_VIEW, parsed);
                intent.setType(mime);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                if (getPackageManager().queryIntentActivities(intent, 0).isEmpty()) {
                    return false;
                }
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        try { startActivity(intent); } catch (Exception e) { /* refused */ }
                    }
                });
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        /** FLAG_KEEP_SCREEN_ON on the Activity window. */
        public boolean keepScreenOn(final boolean on) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    if (on) {
                        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    } else {
                        getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                    }
                }
            });
            return true;
        }

        /**
         * Haptic feedback. style: 0 light, 1 medium, 2 heavy,
         * 3 selection; ms > 0 = a plain timed buzz (iOS approximates it
         * with an impact — Android has the real thing). The VIBRATE
         * permission is a normal one — no runtime dialog.
         */
        public void haptic(final int style, final int ms) {
            Vibrator v = (Vibrator) getSystemService(Context.VIBRATOR_SERVICE);
            if (v == null) return;
            try {
                if (Build.VERSION.SDK_INT >= 26) {
                    // One-shots with amplitude presets keep the symbol
                    // surface at API 26 (createPredefined's EFFECT_*
                    // constants are 29+/30+ and trip older javac
                    // targets); the styles map onto duration+amplitude.
                    int duration = ms > 0 ? ms : (style == 2 ? 40 : style == 3 ? 10 : 25);
                    int amplitude = style == 2 ? 255 : style == 3 ? 80 : 160;
                    v.vibrate(VibrationEffect.createOneShot(duration, amplitude));
                } else {
                    v.vibrate(ms > 0 ? ms : 25);
                }
            } catch (Exception e) {
                // Fire-and-forget contract — never crash the app.
            }
        }

        /**
         * Connectivity flags: -1 = bridge unavailable, 0 = offline,
         * 1 = Wi-Fi connected, 2 = online over anything else, +4 = the
         * Wi-Fi radio is on (not necessarily associated). ACCESS_WIFI_
         * STATE is a normal permission.
         */
        public int networkState() {
            try {
                ConnectivityManager cm = (ConnectivityManager)
                        getSystemService(Context.CONNECTIVITY_SERVICE);
                android.net.NetworkInfo active = cm == null ? null : cm.getActiveNetworkInfo();
                int state;
                if (active != null && active.isConnected()) {
                    state = active.getType() == ConnectivityManager.TYPE_WIFI ? 1 : 2;
                } else {
                    state = 0;
                }
                WifiManager wm = (WifiManager) getApplicationContext()
                        .getSystemService(Context.WIFI_SERVICE);
                if (wm != null && wm.isWifiEnabled()) state |= 4;
                return state;
            } catch (Exception e) {
                return -1;
            }
        }

        /** The ACTION_SEND chooser — fire-and-forget, UI-marshalled. */
        public boolean shareText(final String subject, final String text) {
            runOnUiThread(new Runnable() {
                @Override public void run() {
                    Intent send = new Intent(Intent.ACTION_SEND);
                    send.setType("text/plain");
                    send.putExtra(Intent.EXTRA_SUBJECT, subject);
                    send.putExtra(Intent.EXTRA_TEXT, text);
                    try {
                        startActivity(Intent.createChooser(send, subject));
                    } catch (Exception e) {
                        // no handler — the call still answered true; the
                        // chooser refusal is not actionable data
                    }
                }
            });
            return true;
        }

        /**
         * Sandbox dirs for the sysports UserDirs override. which:
         * 0 files, 1 cache, 2 home (package dir), 3 documents,
         * 4 downloads, 5 pictures, 6 music, 7 videos — the per-type
         * external app dirs (Android/data/<pkg>/…); null without
         * external storage.
         */
        public String userDir(int which) {
            try {
                switch (which) {
                    case 0: return getFilesDir().getAbsolutePath();
                    case 1: return getCacheDir().getAbsolutePath();
                    case 2: return getFilesDir().getParentFile().getAbsolutePath();
                    default: {
                        String type;
                        if (which == 3) type = android.os.Environment.DIRECTORY_DOCUMENTS;
                        else if (which == 4) type = android.os.Environment.DIRECTORY_DOWNLOADS;
                        else if (which == 5) type = android.os.Environment.DIRECTORY_PICTURES;
                        else if (which == 6) type = android.os.Environment.DIRECTORY_MUSIC;
                        else if (which == 7) type = android.os.Environment.DIRECTORY_MOVIES;
                        else return null;
                        File dir = getExternalFilesDir(type);
                        return dir != null ? dir.getAbsolutePath() : null;
                    }
                }
            } catch (Exception e) {
                return null;
            }
        }

        // ==== Plugin executors: audio playback (MediaPlayer pool) and
        // microphone capture (AudioRecord ring) — the sysports
        // Audio/Microphone runners live in Crystal
        // (src/positron/plugins/audio/android_runner.cr) and call
        // these through the JNI bridge. Volume travels as an int
        // percent (the bridge takes no float args); the base × bus ×
        // master math stays in Crystal. ====

        private final Object audioLock = new Object();
        private final java.util.HashMap<Integer, MediaPlayer> audioPlayers =
                new java.util.HashMap<>();
        private int nextAudioId = 1;
        private String sAudioLastError = null;

        /**
         * Start a sound: a fresh MediaPlayer (async-prepare, starts
         * itself when ready). Returns the pool id (0 = refused, reason
         * in audioLastError).
         */
        public int audioPlay(final String path, final boolean loop, int volumePct) {
            synchronized (audioLock) {
                try {
                    final MediaPlayer mp = new MediaPlayer();
                    mp.setDataSource(path);
                    mp.setLooping(loop);
                    final int id = nextAudioId++;
                    mp.setOnPreparedListener(new MediaPlayer.OnPreparedListener() {
                        @Override public void onPrepared(MediaPlayer p) {
                            try { p.start(); } catch (Exception e) { /* raced a stop */ }
                        }
                    });
                    mp.setOnErrorListener(new MediaPlayer.OnErrorListener() {
                        @Override public boolean onError(MediaPlayer p, int what, int extra) {
                            sAudioLastError = "MediaPlayer error " + what + "/" + extra;
                            releasePlayer(id);
                            return true;
                        }
                    });
                    mp.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
                        @Override public void onCompletion(MediaPlayer p) {
                            if (!p.isLooping()) releasePlayer(id);
                        }
                    });
                    float v = Math.max(0, Math.min(100, volumePct)) / 100f;
                    mp.setVolume(v, v);
                    mp.prepareAsync();
                    audioPlayers.put(id, mp);
                    sAudioLastError = null;
                    return id;
                } catch (Exception e) {
                    sAudioLastError = String.valueOf(e.getMessage());
                    return 0;
                }
            }
        }

        private void releasePlayer(int id) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.remove(id);
                if (mp == null) return;
                try { mp.stop(); } catch (Exception e) { /* not started */ }
                try { mp.release(); } catch (Exception e) { /* already gone */ }
            }
        }

        public void audioStop(int id) {
            releasePlayer(id);
        }

        public void audioStopAll() {
            Integer[] ids;
            synchronized (audioLock) {
                ids = audioPlayers.keySet().toArray(new Integer[0]);
            }
            for (int id : ids) releasePlayer(id);
        }

        public void audioSetVolume(int id, int volumePct) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.get(id);
                if (mp == null) return;
                float v = Math.max(0, Math.min(100, volumePct)) / 100f;
                try { mp.setVolume(v, v); } catch (Exception e) { /* mid-release */ }
            }
        }

        /** True while the player lives in the pool (incl. prepare window). */
        public int audioPlaying(int id) {
            synchronized (audioLock) {
                return audioPlayers.containsKey(id) ? 1 : 0;
            }
        }

        public void audioPause(int id) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.get(id);
                if (mp == null) return;
                try { mp.pause(); } catch (Exception e) { /* not prepared yet */ }
            }
        }

        public void audioResume(int id) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.get(id);
                if (mp == null) return;
                try { mp.start(); } catch (Exception e) { /* not prepared yet */ }
            }
        }

        /** Position / duration in milliseconds (0 in idle states). */
        public int audioCursor(int id) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.get(id);
                if (mp == null) return 0;
                try { return mp.getCurrentPosition(); } catch (Exception e) { return 0; }
            }
        }

        public int audioLength(int id) {
            synchronized (audioLock) {
                MediaPlayer mp = audioPlayers.get(id);
                if (mp == null) return 0;
                try { return mp.getDuration(); } catch (Exception e) { return 0; }
            }
        }

        /** The last playback refusal; null after a successful play. */
        public String audioLastError() {
            return sAudioLastError;
        }

        // ---- Microphone: AudioRecord → bounded f32 ring → base64 ----

        private final Object micLock = new Object();
        private final java.util.HashMap<Integer, MicRing> micRings =
                new java.util.HashMap<>();
        private int nextMicId = 1;
        private String sMicLastError = null;

        /**
         * A live capture: AudioRecord on its own thread pushing f32
         * samples into a circular ring (oldest dropped when full —
         * the pull model never blocks the audio thread). Bridge
         * methods drain the ring under micLock.
         */
        private final class MicRing {
            final AudioRecord recorder;
            final Thread thread;
            final float[] ring;
            final int channels;
            int head = 0;   // next write slot
            int count = 0;  // samples in the ring
            volatile boolean capturing = true;

            MicRing(int sampleRate, int channels, int ringFrames) throws Exception {
                this.channels = channels;
                this.ring = new float[ringFrames * channels];
                int channelMask = channels >= 2
                        ? AudioFormat.CHANNEL_IN_STEREO : AudioFormat.CHANNEL_IN_MONO;
                int minBuf = AudioRecord.getMinBufferSize(sampleRate, channelMask,
                        AudioFormat.ENCODING_PCM_16BIT);
                this.recorder = new AudioRecord(MediaRecorder.AudioSource.MIC,
                        sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT,
                        Math.max(minBuf * 2, 4096));
                if (this.recorder.getState() != AudioRecord.STATE_INITIALIZED) {
                    this.recorder.release();
                    throw new Exception("AudioRecord failed to initialize");
                }
                this.thread = new Thread(new Runnable() {
                    @Override public void run() { captureLoop(); }
                }, "positron-mic");
                this.thread.start();
            }

            private void captureLoop() {
                android.media.AudioRecord rec = recorder;
                short[] chunk = new short[1024];
                rec.startRecording();
                while (capturing) {
                    int n;
                    try { n = rec.read(chunk, 0, chunk.length); } catch (Exception e) { break; }
                    if (n <= 0) continue;
                    synchronized (MicRing.this) {
                        for (int i = 0; i < n; i++) {
                            ring[head] = chunk[i] / 32768f;
                            head = (head + 1) % ring.length;
                            if (count < ring.length) count++;
                        }
                    }
                }
                try { rec.stop(); } catch (Exception e) { /* already stopped */ }
            }

            synchronized int availableFrames() {
                return count / channels;
            }

            /** Up to maxFrames frames, little-endian f32 interleaved. */
            synchronized byte[] drain(int maxFrames) {
                int frames = Math.min(availableFrames(), maxFrames);
                int samples = frames * channels;
                byte[] out = new byte[samples * 4];
                int start = (head - count + ring.length) % ring.length;
                for (int i = 0; i < samples; i++) {
                    float v = ring[(start + i) % ring.length];
                    int bits = Float.floatToIntBits(v);
                    out[i * 4] = (byte) (bits & 0xff);
                    out[i * 4 + 1] = (byte) ((bits >> 8) & 0xff);
                    out[i * 4 + 2] = (byte) ((bits >> 16) & 0xff);
                    out[i * 4 + 3] = (byte) ((bits >> 24) & 0xff);
                }
                count -= samples;
                return out;
            }

            void close() {
                capturing = false;
                try { thread.join(500); } catch (InterruptedException e) { /* fine */ }
                recorder.release();
            }
        }

        /**
         * Open the default capture device (RECORD_AUDIO must already
         * be granted — the Crystal runner gates it through
         * checkOsPermission/requestOsPermission). Returns the capture
         * id (0 = refused, reason in micLastError).
         */
        public int micOpen(int sampleRate, int channels, int ringFrames) {
            synchronized (micLock) {
                try {
                    MicRing ring = new MicRing(sampleRate,
                            Math.max(1, Math.min(2, channels)), ringFrames);
                    int id = nextMicId++;
                    micRings.put(id, ring);
                    sMicLastError = null;
                    return id;
                } catch (Exception e) {
                    sMicLastError = String.valueOf(e.getMessage());
                    return 0;
                }
            }
        }

        /** Frames of f32-interleaved PCM waiting in the ring. */
        public int micAvailable(int id) {
            synchronized (micLock) {
                MicRing ring = micRings.get(id);
                return ring == null ? 0 : ring.availableFrames();
            }
        }

        /**
         * Drain up to maxFrames frames as base64 little-endian f32
         * interleaved PCM ("" when nothing was captured yet).
         */
        public String micRead(int id, int maxFrames) {
            synchronized (micLock) {
                MicRing ring = micRings.get(id);
                if (ring == null) return "";
                byte[] out = ring.drain(maxFrames);
                return Base64.encodeToString(out, Base64.NO_WRAP);
            }
        }

        /** Pause/resume capture (the thread keeps draining the device). */
        public void micStop(int id) {
            synchronized (micLock) {
                MicRing ring = micRings.get(id);
                if (ring == null) return;
                try { ring.recorder.stop(); } catch (Exception e) { /* not recording */ }
            }
        }

        public void micStart(int id) {
            synchronized (micLock) {
                MicRing ring = micRings.get(id);
                if (ring == null) return;
                try { ring.recorder.startRecording(); } catch (Exception e) { /* released */ }
            }
        }

        public void micClose(int id) {
            MicRing ring;
            synchronized (micLock) {
                ring = micRings.remove(id);
            }
            if (ring != null) ring.close();
        }

        /** The last capture refusal; null after a successful open. */
        public String micLastError() {
            return sMicLastError;
        }

        // ==== Plugin executors: the SAF tree surface (storage plugin /
        // Sysports::Storage) — DocumentsContract over ContentResolver.
        // Wire protocol (parsed in the shard): stat → "D|F\tsize\t
        // mtime\tname", list → "name\tD|F\tsize\tmtime\turi" per line;
        // reads/writes travel as base64 (the bridge takes no byte[]
        // through the JNI seam). Most uri arguments are tree-scoped
        // DOCUMENT uris (docUriOf converts); plain document uris (file
        // picker results) query as-is. ====

        private String docIdOf(Uri u) {
            java.util.List<String> seg = u.getPathSegments();
            return seg.isEmpty() ? null : seg.get(seg.size() - 1);
        }

        private Uri docUriOf(Uri u) {
            String docId = docIdOf(u);
            return docId == null ? null
                    : DocumentsContract.buildDocumentUriUsingTree(u, docId);
        }

        /** The root DOCUMENT uri of a tree pick, or null. */
        public String treeRoot(String treeUri) {
            try {
                Uri doc = docUriOf(Uri.parse(treeUri));
                return doc == null ? null : doc.toString();
            } catch (Exception e) {
                return null;
            }
        }

        /** "D|F\tsize\tmtime\tname" for a document uri, or null. */
        public String treeStat(String uri) {
            try {
                Uri u = Uri.parse(uri);
                // tree-scoped → document uri; plain document uri (file
                // picker) queries as-is.
                Uri doc = DocumentsContract.isTreeUri(u) ? docUriOf(u) : u;
                if (doc == null) return null;
                Cursor c = getContentResolver().query(doc, new String[]{
                        DocumentsContract.Document.COLUMN_MIME_TYPE,
                        DocumentsContract.Document.COLUMN_SIZE,
                        DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME},
                        null, null, null);
                if (c == null) return null;
                try {
                    if (!c.moveToFirst()) return null;
                    boolean dir = DocumentsContract.Document.MIME_TYPE_DIR
                            .equals(c.getString(0));
                    return (dir ? "D" : "F") + "\t" + c.getLong(1) + "\t"
                            + (c.getLong(2) / 1000L)
                            + "\t" + (c.isNull(3) ? "" : c.getString(3));
                } finally {
                    c.close();
                }
            } catch (Exception e) {
                return null;
            }
        }

        /** "name\tD|F\tsize\tmtime\turi" per line ("" = empty dir, null = failed). */
        public String treeList(String dirUri) {
            try {
                Uri u = Uri.parse(dirUri);
                String docId = docIdOf(u);
                if (docId == null) return null;
                Uri children = DocumentsContract
                        .buildChildDocumentsUriUsingTree(u, docId);
                Cursor c = getContentResolver().query(children, new String[]{
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_MIME_TYPE,
                        DocumentsContract.Document.COLUMN_SIZE,
                        DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID},
                        null, null, null);
                if (c == null) return null;
                StringBuilder sb = new StringBuilder();
                try {
                    while (c.moveToNext()) {
                        String name = c.getString(0);
                        String childId = c.getString(4);
                        if (name == null || childId == null) continue;
                        boolean dir = DocumentsContract.Document.MIME_TYPE_DIR
                                .equals(c.getString(1));
                        Uri doc = DocumentsContract.buildDocumentUriUsingTree(u, childId);
                        if (sb.length() > 0) sb.append('\n');
                        sb.append(name.replace('\t', ' ').replace('\n', ' '))
                          .append('\t').append(dir ? 'D' : 'F')
                          .append('\t').append(c.getLong(2))
                          .append('\t').append(c.getLong(3) / 1000L)
                          .append('\t').append(doc.toString());
                    }
                } finally {
                    c.close();
                }
                return sb.toString();
            } catch (Exception e) {
                return null;
            }
        }

        /**
         * Up to `len` bytes at `offset` as base64; "" = EOF before
         * offset, null = error.
         */
        public String treeRead(String uri, long offset, int len) {
            if (len <= 0) return null;
            try {
                InputStream in = getContentResolver().openInputStream(Uri.parse(uri));
                if (in == null) return null;
                try {
                    long skipped = 0;
                    while (skipped < offset) {
                        long n = in.skip(offset - skipped);
                        if (n <= 0) break;
                        skipped += n;
                    }
                    if (skipped < offset) return ""; // EOF before offset
                    java.io.ByteArrayOutputStream bo = new java.io.ByteArrayOutputStream(
                            Math.min(len, 64 * 1024));
                    byte[] buf = new byte[Math.min(len, 64 * 1024)];
                    int total = 0, n;
                    while (total < len && (n = in.read(buf, 0,
                            Math.min(buf.length, len - total))) > 0) {
                        bo.write(buf, 0, n);
                        total += n;
                    }
                    return Base64.encodeToString(bo.toByteArray(), Base64.NO_WRAP);
                } finally {
                    in.close();
                }
            } catch (Exception e) {
                return null;
            }
        }

        /** Write/append a base64 payload to a document uri. */
        public boolean treeWrite(String uri, String base64, boolean append) {
            try {
                byte[] data = Base64.decode(base64, Base64.NO_WRAP);
                OutputStream out = getContentResolver().openOutputStream(
                        Uri.parse(uri), append ? "wa" : "w");
                if (out == null) return false;
                try {
                    out.write(data);
                    out.flush();
                    return true;
                } finally {
                    out.close();
                }
            } catch (Exception e) {
                return false;
            }
        }

        /** Create a document/folder in `parentUri`: the new uri, or null. */
        public String treeCreate(String parentUri, String name, boolean dir) {
            try {
                Uri parent = docUriOf(Uri.parse(parentUri));
                if (parent == null) return null;
                String mime = dir
                        ? DocumentsContract.Document.MIME_TYPE_DIR
                        : "application/octet-stream";
                Uri doc = DocumentsContract.createDocument(
                        getContentResolver(), parent, mime, name);
                return doc == null ? null : doc.toString();
            } catch (Exception e) {
                return null;
            }
        }

        public boolean treeDelete(String uri) {
            try {
                return DocumentsContract.deleteDocument(
                        getContentResolver(), docUriOf(Uri.parse(uri)));
            } catch (Exception e) {
                return false;
            }
        }

        /** New uri, or null (providers may refuse renameDocument). */
        public String treeRename(String uri, String name) {
            try {
                Uri doc = DocumentsContract.renameDocument(
                        getContentResolver(), docUriOf(Uri.parse(uri)), name);
                return doc == null ? null : doc.toString();
            } catch (Exception e) {
                return null;
            }
        }
    }
}
