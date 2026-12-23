package my.trans;

import android.app.Activity;
import android.content.*;
import android.widget.Toast;

public final class Copy extends Activity {
  public void onWindowFocusChanged(boolean focused) {
    super.onWindowFocusChanged(focused);
    if (!focused || isFinishing()) return;
    if (!Link.last.isEmpty()) {
      getSystemService(ClipboardManager.class)
          .setPrimaryClip(ClipData.newPlainText("MyTrans", Link.last));
    } else Toast.makeText(this, "文字已过期", Toast.LENGTH_SHORT).show();
    finish();
  }
}
