package dev.serambi.app;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Typeface;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * A thin, full-screen shell around the Serambi panel.
 *
 * Deliberately avoids a browser: Android Chrome only offers a real home-screen
 * install for HTTPS origins, so a plain HTTP panel on the LAN would open with
 * browser chrome. This loads the same page in a WebView and remembers the
 * address, so the icon behaves like an app.
 */
public class MainActivity extends Activity {

    // Legacy name on purpose: changing it orphans the token already stored on
    // every paired tablet, which means everyone re-pairs to gain nothing.
    private static final String PREFS = "awang";
    private static final String KEY_URL = "url";
    private static final String KEY_TOKEN = "token";
    private static final int BG = 0xFF0B0E13;
    private static final int FG = 0xFFE8ECF3;
    private static final int MUTED = 0xFF8A93A6;
    private static final int ACCENT = 0xFF30AFEF;

    private WebView web;
    private LinearLayout setup;
    private EditText field;
    private EditText codeField;
    private Button goBtn;
    private TextView hint;
    private int loadAttempts = 0;

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);

        web = new WebView(this);
        // The page's gear menu asks the shell to show the setup screen. A
        // long-press shortcut used to do this, but it fired while selecting text
        // to copy — an everyday action — and hijacked it with a full-screen
        // setup page. Only the page's own control may open setup now.
        web.addJavascriptInterface(new SetupBridge(), "SerambiNative");
        // WebView has no Notification API; the page calls this instead when the
        // reader turns alerts on (window.SerambiNotify).
        web.addJavascriptInterface(new NotifyBridge(), "SerambiNotify");
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setLoadWithOverviewMode(true);
        s.setUseWideViewPort(true);
        s.setBuiltInZoomControls(false);
        s.setMediaPlaybackRequiresUserGesture(false);
        web.setBackgroundColor(BG);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                String u = r.getUrl().toString();
                return !(u.startsWith("http://") || u.startsWith("https://"));
            }

            @Override
            public void onPageFinished(WebView v, String url) {
                // Deliberately does not reset loadAttempts: an error page fires
                // this too, which made the retry counter loop forever instead of
                // ever reaching the retry screen.
            }

            @Override
            public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) {
                if (!r.isForMainFrame()) return;
                // The first load after a cold start can race the network stack.
                // Retry quietly rather than dumping the user back to setup.
                if (loadAttempts < 3) {
                    loadAttempts++;
                    v.postDelayed(new Runnable() {
                        @Override
                        public void run() {
                            web.reload();
                        }
                    }, 1200L);
                } else {
                    loadAttempts = 0;
                    showSetup("Can't reach the server.\n\nIs the Mac awake and on the same Wi-Fi?");
                }
            }
        });
        root.addView(web, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        setup = buildSetup();
        root.addView(setup, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        setContentView(root);

        String saved = prefs().getString(KEY_URL, null);
        if (saved == null || saved.trim().isEmpty()) {
            showSetup(null);
        } else {
            load(saved);
        }
    }

    private SharedPreferences prefs() {
        return getSharedPreferences(PREFS, MODE_PRIVATE);
    }

    private LinearLayout buildSetup() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setBackgroundColor(BG);
        int pad = dp(28);
        box.setPadding(pad, pad, pad, pad);

        TextView title = new TextView(this);
        title.setText("Serambi");
        title.setTextColor(FG);
        title.setTextSize(24);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setGravity(Gravity.CENTER);
        box.addView(title);

        hint = new TextView(this);
        hint.setText("Type the address and the pairing code shown by serambi --pair\n"
                + "on the Mac. Both fields together — the code is asked for once.");
        hint.setTextColor(MUTED);
        hint.setTextSize(14);
        hint.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams hp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hp.topMargin = dp(10);
        hp.bottomMargin = dp(18);
        box.addView(hint, hp);

        field = new EditText(this);
        // A shape, not an address. This once carried the author's LAN IP, which
        // leaked a private address into a public APK and read to users as a
        // pre-filled default that then failed to connect.
        field.setHint("your-mac.tailnet-name.ts.net");
        field.setTextColor(FG);
        field.setHintTextColor(MUTED);
        field.setTextSize(16);
        field.setSingleLine(true);
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        field.setBackgroundColor(0xFF171C25);
        field.setPadding(dp(14), dp(12), dp(14), dp(12));
        LinearLayout.LayoutParams fp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        box.addView(field, fp);

        codeField = new EditText(this);
        codeField.setHint("pairing code (only first time)");
        codeField.setTextColor(FG);
        codeField.setHintTextColor(MUTED);
        codeField.setTextSize(16);
        codeField.setSingleLine(true);
        codeField.setInputType(InputType.TYPE_CLASS_NUMBER);
        codeField.setBackgroundColor(0xFF171C25);
        codeField.setPadding(dp(14), dp(12), dp(14), dp(12));
        LinearLayout.LayoutParams cp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        cp.topMargin = dp(8);
        box.addView(codeField, cp);

        goBtn = new Button(this);
        goBtn.setText("Connect");
        goBtn.setTextColor(Color.WHITE);
        goBtn.setTextSize(16);
        goBtn.setBackgroundColor(ACCENT);
        LinearLayout.LayoutParams gp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        gp.topMargin = dp(14);
        box.addView(goBtn, gp);
        goBtn.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                String url = normalise(field.getText().toString());
                if (url.isEmpty()) return;
                pairThenLoad(url, codeField.getText().toString());
            }
        });

        Button reset = new Button(this);
        reset.setText("Change address");
        reset.setTextColor(MUTED);
        reset.setTextSize(13);
        reset.setBackgroundColor(Color.TRANSPARENT);
        LinearLayout.LayoutParams rp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        rp.topMargin = dp(6);
        rp.gravity = Gravity.CENTER;
        box.addView(reset, rp);
        reset.setVisibility(View.GONE);
        // Shown only when an address is already stored, where "change" means
        // "clear this so I can type the other one".
        reset.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                field.setText("");
                field.requestFocus();
                hint.setText("Type the new address, then tap Retry.");
            }
        });
        changeBtn = reset;

        TextView ver = new TextView(this);
        // Read it from the manifest instead of a literal: a hardcoded string
        // drifted from the real version twice, and a version label that lies is
        // worse than none — it makes "which build am I running?" unanswerable.
        String vname = "?";
        try {
            vname = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
        } catch (Exception ignored) {
        }
        ver.setText("v" + vname);
        ver.setTextColor(MUTED);
        ver.setTextSize(11);
        ver.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams vp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        vp.topMargin = dp(24);
        vp.gravity = Gravity.CENTER;
        box.addView(ver, vp);

        return box;
    }

    /** "192.168.0.175:8791" or "http://host:port/" both work. */
    private String normalise(String raw) {
        String u = raw == null ? "" : raw.trim();
        if (u.isEmpty()) return "";
        if (!u.startsWith("http://") && !u.startsWith("https://")) u = "http://" + u;
        if (!u.endsWith("/")) u = u + "/";
        return u;
    }

    private Button changeBtn;

    /**
     * Exposed to the page as `window.SerambiNative`. Deliberately one method:
     * a wider bridge on a WebView whose address the user can point anywhere is
     * an attack surface, and the only thing the page legitimately needs is
     * "show the setup screen".
     */
    private class SetupBridge {
        @android.webkit.JavascriptInterface
        public void openSetup() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    showSetup(null);
                }
            });
        }
    }

    private static final String NOTIFY_CHANNEL = "serambi";
    private static final int NOTIFY_PERM = 77;
    private String pendingTag, pendingTitle, pendingBody;

    /** Lets the page raise a system notification — WebView has no Notification API. */
    private class NotifyBridge {
        @android.webkit.JavascriptInterface
        public void post(final String json) {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    try {
                        org.json.JSONObject o = new org.json.JSONObject(json);
                        showNotification(o.optString("tag", "serambi"),
                                o.optString("title", "Serambi"),
                                o.optString("body", ""));
                    } catch (Exception ignored) { }
                }
            });
        }
    }

    private void showNotification(String tag, String title, String body) {
        NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm == null) return;
        if (Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED) {
            // Ask once, then post what was waiting so the first alert is not lost.
            pendingTag = tag; pendingTitle = title; pendingBody = body;
            requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, NOTIFY_PERM);
            return;
        }
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel ch = new NotificationChannel(NOTIFY_CHANNEL, "Serambi",
                    NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Replies and approvals from your agent");
            nm.createNotificationChannel(ch);
        }
        Notification.Builder b = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(this, NOTIFY_CHANNEL)
                : new Notification.Builder(this);
        b.setSmallIcon(android.R.drawable.stat_notify_chat)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(new Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true);
        Intent open = new Intent(this, MainActivity.class);
        open.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= 23) flags |= PendingIntent.FLAG_IMMUTABLE;
        b.setContentIntent(PendingIntent.getActivity(this, 0, open, flags));
        nm.notify(tag.hashCode(), b.build());
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] granted) {
        super.onRequestPermissionsResult(code, perms, granted);
        if (code == NOTIFY_PERM && granted.length > 0 && granted[0] == PackageManager.PERMISSION_GRANTED
                && pendingTitle != null) {
            showNotification(pendingTag, pendingTitle, pendingBody);
            pendingTitle = null;
        }
    }

    private void showSetup(String message) {
        web.setVisibility(View.GONE);
        setup.setVisibility(View.VISIBLE);
        String saved = prefs().getString(KEY_URL, null);
        String token = prefs().getString(KEY_TOKEN, null);
        boolean paired = token != null && !token.isEmpty();
        // Already paired: this screen is a retry, not a re-pair. Asking for a
        // code here is what makes it feel like the whole routine repeats.
        codeField.setVisibility(paired ? View.GONE : View.VISIBLE);
        goBtn.setText(paired ? "Retry" : "Connect");
        if (saved != null) field.setText(saved.replace("http://", "").replaceAll("/$", ""));
        if (changeBtn != null) changeBtn.setVisibility(saved != null ? View.VISIBLE : View.GONE);
        if (message != null) {
            hint.setText(message);
        } else if (paired) {
            hint.setText("Tap Retry to reconnect.");
        }
        // Only a first-time pair needs typing; a retry is one tap.
        if (!paired) field.requestFocus();
    }

    private void load(final String base) {
        // Probe before handing the URL to the WebView. If the server is asleep,
        // loading it shows Chrome's own error page — which also prints the token
        // sitting in the query string.
        hint.setText("Connecting…");
        new Thread(new Runnable() {
            @Override
            public void run() {
                boolean up;
                try {
                    java.net.HttpURLConnection c = (java.net.HttpURLConnection)
                            new java.net.URL(base + "api/health").openConnection();
                    c.setConnectTimeout(8000);
                    c.setReadTimeout(8000);
                    up = c.getResponseCode() == 200;
                } catch (Exception e) {
                    up = false;
                }
                final boolean reachable = up;
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        if (reachable) {
                            actuallyLoad(base);
                        } else {
                            // Naming the address it tried turns a dead end into a
                            // diagnosis: the wrong host and the wrong network look
                            // identical otherwise.
                            String host = base.replace("http://", "").replace("https://", "");
                            showSetup("Can't reach " + host + "\n\n"
                                    + "The Mac must be awake. Check the address "
                                    + "matches what serambi --pair printed.");
                        }
                    }
                });
            }
        }).start();
    }

    private void actuallyLoad(String url) {
        setup.setVisibility(View.GONE);
        web.setVisibility(View.VISIBLE);
        loadAttempts = 0;
        // Otherwise the soft keyboard stays raised over the panel after pairing.
        field.clearFocus();
        codeField.clearFocus();
        try {
            android.view.inputmethod.InputMethodManager imm =
                    (android.view.inputmethod.InputMethodManager)
                            getSystemService(INPUT_METHOD_SERVICE);
            if (imm != null) imm.hideSoftInputFromWindow(web.getWindowToken(), 0);
        } catch (Exception ignored) {
        }
        // Always present the credential: Android's WebView cookie store is not
        // guaranteed to survive process death, and a 30-day cookie that vanishes
        // means a pairing prompt on every launch.
        String token = prefs().getString(KEY_TOKEN, null);
        String target = url;
        if (token != null && !token.isEmpty()) {
            target = url + "?t=" + android.net.Uri.encode(token);
        }
        web.loadUrl(target);
    }

    /** Exchange a pairing code for the long-lived token, then load. */
    private void pairThenLoad(final String base, final String rawCode) {
        final String code = rawCode == null ? "" : rawCode.trim();
        if (code.isEmpty()) {
            prefs().edit().putString(KEY_URL, base).apply();
            load(base);
            return;
        }
        hint.setText("Pairing…");
        new Thread(new Runnable() {
            @Override
            public void run() {
                String token = null;
                String error = "Wrong or expired code.\nGet a fresh one on the Mac: serambi --pair";
                try {
                    String body = postJson(base + "api/pair/redeem", "{\"code\":\"" + code + "\"}");
                    token = jsonString(body, "token");
                    if (token == null) {
                        String msg = jsonString(body, "error");
                        if (msg != null) error = msg;
                    }
                } catch (Exception e) {
                    error = "Can't reach the server.\n\nIs the Mac awake and on the same Wi-Fi?";
                }
                final String gotToken = token;
                final String gotError = error;
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        if (gotToken != null) {
                            prefs().edit().putString(KEY_URL, base)
                                    .putString(KEY_TOKEN, gotToken).apply();
                            codeField.setText("");
                            hint.setText("");
                            load(base);
                        } else {
                            hint.setText(gotError);
                        }
                    }
                });
            }
        }).start();
    }

    private String postJson(String url, String body) throws Exception {
        java.net.HttpURLConnection c =
                (java.net.HttpURLConnection) new java.net.URL(url).openConnection();
        c.setRequestMethod("POST");
        c.setConnectTimeout(8000);
        c.setReadTimeout(8000);
        c.setDoOutput(true);
        c.setRequestProperty("Content-Type", "application/json");
        java.io.OutputStream os = c.getOutputStream();
        os.write(body.getBytes("UTF-8"));
        os.close();
        java.io.InputStream is = c.getResponseCode() >= 400 ? c.getErrorStream() : c.getInputStream();
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        byte[] buf = new byte[4096];
        int n;
        while (is != null && (n = is.read(buf)) > 0) out.write(buf, 0, n);
        return out.toString("UTF-8");
    }

    /** Minimal field reader: the payload is a tiny flat JSON object. */
    private static String jsonString(String json, String key) {
        if (json == null) return null;
        String k = "\"" + key + "\"";
        int i = json.indexOf(k);
        if (i < 0) return null;
        int colon = json.indexOf(':', i + k.length());
        if (colon < 0) return null;
        int q1 = json.indexOf('"', colon + 1);
        if (q1 < 0) return null;
        int q2 = json.indexOf('"', q1 + 1);
        if (q2 < 0) return null;
        return json.substring(q1 + 1, q2);
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    @Override
    public void onBackPressed() {
        if (setup.getVisibility() == View.VISIBLE) {
            finish();
        } else if (web.canGoBack()) {
            web.goBack();
        } else {
            // At the root of the panel there is nowhere to go back to, so land on
            // the setup screen: once paired, this is the only route to the address
            // field, and exiting instead stranded anyone who moved the Mac.
            showSetup(null);
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        if (web != null) web.onPause();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (web != null) web.onResume();
    }
}
