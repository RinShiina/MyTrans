package my.trans.direct;

import android.app.Activity;
import android.app.ActivityOptions;
import android.app.PendingIntent;
import android.os.Build;
import android.os.Bundle;
import android.widget.Button;

// Explicit foreground lab step. Only the user can approve the system prompt.
public class ScanPermission extends Activity {
  @Override public void onCreate(Bundle state) {
    super.onCreate(state);
    if (getIntent().getBooleanExtra("observeOnly", false)) {
      android.widget.TextView notice = new android.widget.TextView(this);
      notice.setText("MyTrans Lab · 正在测试附近设备发现");
      notice.setGravity(android.view.Gravity.CENTER);
      setContentView(notice);
      return;
    }
    Button check = new Button(this);
    check.setText("检查附近设备");
    check.setOnClickListener(v -> {
      check.setEnabled(false);
      requestPermission();
    });
    android.widget.FrameLayout layout = new android.widget.FrameLayout(this);
    layout.addView(check, new android.widget.FrameLayout.LayoutParams(
        -2, -2, android.view.Gravity.CENTER));
    setContentView(layout);
  }

  private void requestPermission() {
    new Thread(() -> {
      try (SharingScan scan = new SharingScan(this, new Bundle())) {
        PendingIntent permission = scan.permission();
        runOnUiThread(() -> {
          if (isFinishing() || isDestroyed()) return;
          if (permission == null) { finish(); return; }
          ActivityOptions options = ActivityOptions.makeBasic();
          if (Build.VERSION.SDK_INT >= 36)
            options.setPendingIntentBackgroundActivityStartMode(
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_IF_VISIBLE);
          try {
            startIntentSenderForResult(permission.getIntentSender(), 1, null, 0, 0, 0, options.toBundle());
          } catch (android.content.IntentSender.SendIntentException e) { finish(); }
        });
      } catch (RuntimeException e) { runOnUiThread(this::finish); }
    }).start();
  }

  @Override protected void onActivityResult(int request, int result, android.content.Intent data) {
    super.onActivityResult(request, result, data);
    finish();
  }
}
