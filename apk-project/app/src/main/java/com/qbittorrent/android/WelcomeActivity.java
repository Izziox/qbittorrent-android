package com.qbittorrent.android;

import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.os.Environment;
import android.view.View;
import android.view.animation.AlphaAnimation;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import androidx.appcompat.app.AppCompatActivity;

public class WelcomeActivity extends AppCompatActivity {

    private EditText etPort;
    private EditText etPath;
    private LinearLayout cardVuetorrent;
    private LinearLayout cardDefault;
    private TextView tvCompatibilityHint;
    private String selectedUI = "vuetorrent";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        SharedPreferences prefs = getSharedPreferences("qbt_prefs", MODE_PRIVATE);
        if (prefs.getBoolean("setup_done", false)) {
            startActivity(new Intent(this, MainActivity.class));
            finish();
            return;
        }

        setContentView(R.layout.activity_welcome);
        PageAppearance.apply(this);

        TextView title = findViewById(R.id.tvWelcomeTitle);
        AlphaAnimation fadeIn = new AlphaAnimation(0f, 1f);
        fadeIn.setDuration(800);
        title.startAnimation(fadeIn);

        etPort = findViewById(R.id.etWelcomePort);
        etPath = findViewById(R.id.etWelcomePath);
        cardVuetorrent = findViewById(R.id.cardVuetorrent);
        cardDefault = findViewById(R.id.cardDefault);
        tvCompatibilityHint = findViewById(R.id.tvCompatibilityHint);
        cardVuetorrent.setClipToOutline(true);
        cardDefault.setClipToOutline(true);

        // 默认下载路径
        etPath.setText(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).getAbsolutePath());

        cardVuetorrent.setOnClickListener(v -> {
            selectedUI = "vuetorrent";
            cardVuetorrent.setBackgroundResource(R.drawable.card_selected_bg);
            cardDefault.setBackgroundResource(R.drawable.card_bg);
        });
        cardDefault.setOnClickListener(v -> {
            selectedUI = "default";
            cardDefault.setBackgroundResource(R.drawable.card_selected_bg);
            cardVuetorrent.setBackgroundResource(R.drawable.card_bg);
        });

        // 默认选中 VueTorrent
        cardVuetorrent.setBackgroundResource(R.drawable.card_selected_bg);
        updateCompatibilityHint();

        findViewById(R.id.btnStart).setOnClickListener(v -> startApp());
    }

    private void startApp() {
        String portStr = etPort.getText().toString().trim();
        String path = etPath.getText().toString().trim();

        if (portStr.isEmpty()) {
            Toast.makeText(this, "请输入端口号", Toast.LENGTH_SHORT).show();
            return;
        }

        Integer parsed = QbtConfig.parsePort(portStr);
        if (parsed == null) {
            Toast.makeText(this, "无效端口号 (范围 1024-65535)", Toast.LENGTH_SHORT).show();
            return;
        }
        int port = parsed;

        if (path.isEmpty()) {
            Toast.makeText(this, "请输入下载路径", Toast.LENGTH_SHORT).show();
            return;
        }

        if ("vuetorrent".equals(selectedUI)
                && WebViewCompatibility.isVueTorrentUnsupported(this)) {
            new MaterialAlertDialogBuilder(this)
                    .setTitle("VueTorrent 不兼容当前设备")
                    .setMessage(WebViewCompatibility.getVueTorrentWarning(this))
                    .setPositiveButton("切换为原版 WebUI", (dialog, which) -> {
                        selectedUI = "default";
                        cardDefault.setBackgroundResource(R.drawable.card_selected_bg);
                        cardVuetorrent.setBackgroundResource(R.drawable.card_bg);
                    })
                    .setNegativeButton("取消", null)
                    .show();
            return;
        }

        SharedPreferences prefs = getSharedPreferences("qbt_prefs", MODE_PRIVATE);
        prefs.edit()
                .putString("webui_type", selectedUI)
                .putInt("webui_port", port)
                .putString("download_path", path)
                .putBoolean("setup_done", true)
                .apply();

        startActivity(new Intent(this, MainActivity.class));
        overridePendingTransition(android.R.anim.fade_in, android.R.anim.fade_out);
        finish();
    }

    private void updateCompatibilityHint() {
        if (tvCompatibilityHint == null) return;
        tvCompatibilityHint.setVisibility(WebViewCompatibility.isVueTorrentUnsupported(this)
                ? View.VISIBLE : View.GONE);
    }

}
