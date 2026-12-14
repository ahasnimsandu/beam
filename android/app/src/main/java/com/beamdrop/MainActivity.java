package com.beamdrop;

import android.Manifest;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.hardware.Camera;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.HandlerThread;
import android.provider.MediaStore;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import android.app.Activity;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.zip.CRC32;

// Beam (Android): send and receive files with the ColorBurst colour pattern.
// Camera only. No Wi-Fi. No QR code.
public class MainActivity extends Activity implements Camera.PreviewCallback {

    private static final int REQ_CAM = 1;
    private static final int REQ_PICK = 2;

    private float dp = 1f;

    private boolean sendMode = true;
    private boolean sending = false;

    // Send state: pre-rendered ColorBurst frames cycling
    private ArrayList<Bitmap> sendBitmaps = new ArrayList<>();
    private int sendIdx = 0;                 // cursor into sendBitmaps (first pass)
    private int resendCursor = 0;            // cursor into sortedResend list (later passes)
    private ArrayList<Integer> sortedResend = new ArrayList<>();
    private Handler sendHandler = new Handler(android.os.Looper.getMainLooper());
    private Runnable sendRunnable;
    private Runnable readyFallbackRunnable;
    private ImageView cbImage;
    private TextView sendInfo;
    private TextView sendFrameLabel;
    private Button chooseBtn;
    private Button stopBtn;
    private Bitmap helloBitmap;
    private boolean sendLocked = false;
    private int sessionID = 0;
    private Set<Integer> missingFrames = new HashSet<>();
    private final Map<Integer, byte[]> ackChunks = new HashMap<>();
    private int ackChunkCount = 0;
    private long lastAckAt = 0;

    // Receive state
    private Camera camera;
    private SurfaceView surfaceView;
    private SurfaceHolder holder;
    private HandlerThread decodeThread;
    private Handler decodeHandler;
    private volatile boolean decodingRecv = false;
    private CBAssembler assembler = new CBAssembler();
    private TextView recvStatus;
    private TextView recvFile;
    private TextView recvSize;
    private TextView recvChunks;
    private TextView recvProgressLabel;
    private ProgressBar recvProgress;
    private Button recvToggleBtn;
    private Button recvResetBtn;
    private boolean cameraRunning = false;
    private ImageView readyImage;
    private boolean readyFlashed = false;
    private Runnable ackRunnable;

    // Sender camera (reads READY/ACK/DONE back while sending)
    private Camera sendCamera;
    private SurfaceView sendSurfaceView;
    private SurfaceHolder sendHolder;
    private HandlerThread sendDecodeThread;
    private Handler sendDecodeHandler;
    private volatile boolean decodingSend = false;
    private boolean sendCameraRunning = false;
    private boolean sendSurfaceReady = false;
    private boolean recvSurfaceReady = false;

    private LinearLayout root;
    private LinearLayout sendPanel;
    private LinearLayout recvPanel;
    private Button tabSend;
    private Button tabRecv;

    private int dp(int v) { return Math.round(v * dp); }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        dp = getResources().getDisplayMetrics().density;
        buildUI();
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, REQ_CAM);
        }
        refreshHandler.post(refreshRunnable);
    }

    private void buildUI() {
        int screenW = getResources().getDisplayMetrics().widthPixels;
        int patternPx = Math.min(screenW - dp(48), dp(420));

        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(16), dp(16), dp(16), dp(16));
        root.setBackgroundColor(Color.parseColor("#F7F3EB"));

        TextView title = new TextView(this);
        title.setText("Beam");
        title.setTextSize(26);
        title.setTypeface(android.graphics.Typeface.SERIF, android.graphics.Typeface.BOLD);
        title.setTextColor(Color.parseColor("#1F1C19"));
        root.addView(title);

        TextView sub = new TextView(this);
        sub.setText("Share files through a living colour-dot pattern. No QR, no Wi-Fi — camera only.");
        sub.setTextSize(13);
        sub.setTextColor(Color.parseColor("#6F665A"));
        root.addView(sub);

        LinearLayout tabs = new LinearLayout(this);
        tabs.setOrientation(LinearLayout.HORIZONTAL);
        tabs.setPadding(0, dp(14), 0, dp(14));
        tabSend = new Button(this); tabSend.setText("Send"); tabSend.setTextSize(16);
        tabRecv = new Button(this); tabRecv.setText("Receive"); tabRecv.setTextSize(16);
        LinearLayout.LayoutParams tp = new LinearLayout.LayoutParams(0, dp(50), 1);
        tabs.addView(tabSend, tp);
        tabs.addView(tabRecv, tp);
        root.addView(tabs);
        tabSend.setOnClickListener(v -> switchTab(true));
        tabRecv.setOnClickListener(v -> switchTab(false));

        sendPanel = buildSendPanel(patternPx);
        recvPanel = buildRecvPanel(patternPx);
        root.addView(sendPanel);
        root.addView(recvPanel);

        ScrollView sv = new ScrollView(this);
        sv.addView(root);
        setContentView(sv);

        switchTab(true);
    }

    private LinearLayout.LayoutParams matchWrap() {
        return new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    }

    private LinearLayout buildSendPanel(int patternPx) {
        LinearLayout p = new LinearLayout(this);
        p.setOrientation(LinearLayout.VERTICAL);

        chooseBtn = new Button(this);
        chooseBtn.setText("Choose File…");
        chooseBtn.setTextSize(17);
        LinearLayout.LayoutParams bp = matchWrap();
        bp.height = dp(56);
        bp.topMargin = dp(6);
        p.addView(chooseBtn, bp);
        chooseBtn.setOnClickListener(v -> pickFile());

        TextView hint = new TextView(this);
        hint.setText("Point the other phone camera at the pattern below. Keep both still.");
        hint.setTextSize(12);
        hint.setTextColor(Color.parseColor("#6F665A"));
        hint.setPadding(0, dp(8), 0, dp(4));
        p.addView(hint, matchWrap());

        cbImage = new ImageView(this);
        cbImage.setBackgroundColor(Color.BLACK);
        cbImage.setScaleType(ImageView.ScaleType.FIT_CENTER);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(patternPx, patternPx);
        lp.gravity = android.view.Gravity.CENTER_HORIZONTAL;
        lp.topMargin = dp(8);
        p.addView(cbImage, lp);
        cbImage.setVisibility(View.GONE);

        // Small camera view: reads the other screen's flashes (READY / ACK / DONE).
        TextView camLabel = new TextView(this);
        camLabel.setText("This phone's camera (reads the reply flashes):");
        camLabel.setTextSize(11);
        camLabel.setTextColor(Color.parseColor("#9C9487"));
        camLabel.setPadding(0, dp(10), 0, dp(2));
        p.addView(camLabel, matchWrap());

        sendSurfaceView = new SurfaceView(this);
        int camW = Math.min(getResources().getDisplayMetrics().widthPixels - dp(32), dp(360));
        LinearLayout.LayoutParams scp = new LinearLayout.LayoutParams(camW, camW * 3 / 4);
        scp.gravity = android.view.Gravity.CENTER_HORIZONTAL;
        p.addView(sendSurfaceView, scp);
        sendHolder = sendSurfaceView.getHolder();
        sendHolder.addCallback(new SurfaceHolder.Callback() {
            @Override public void surfaceCreated(SurfaceHolder h) {
                sendSurfaceReady = true;
                if (sending) startSendCamera();
            }
            @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int hgt) {}
            @Override public void surfaceDestroyed(SurfaceHolder h) {
                sendSurfaceReady = false;
                if (sendCameraRunning) stopSendCamera();
            }
        });

        sendFrameLabel = new TextView(this);
        sendFrameLabel.setTextSize(13);
        sendFrameLabel.setTextColor(Color.parseColor("#1F1C19"));
        sendFrameLabel.setPadding(0, dp(10), 0, dp(2));
        sendFrameLabel.setText("Pick a file to start.");
        p.addView(sendFrameLabel, matchWrap());

        sendInfo = new TextView(this);
        sendInfo.setTextSize(12);
        sendInfo.setTextColor(Color.parseColor("#6F665A"));
        p.addView(sendInfo, matchWrap());

        stopBtn = new Button(this);
        stopBtn.setText("Stop");
        stopBtn.setTextSize(15);
        LinearLayout.LayoutParams sp = matchWrap();
        sp.height = dp(50);
        sp.topMargin = dp(12);
        p.addView(stopBtn, sp);
        stopBtn.setOnClickListener(v -> stopSending());

        return p;
    }

    private LinearLayout buildRecvPanel(int patternPx) {
        LinearLayout p = new LinearLayout(this);
        p.setOrientation(LinearLayout.VERTICAL);

        TextView hint = new TextView(this);
        hint.setText("Point this camera at the sender's pattern. Hold still. If you move away, the transfer pauses — nothing is lost.");
        hint.setTextSize(12);
        hint.setTextColor(Color.parseColor("#6F665A"));
        hint.setPadding(0, dp(6), 0, dp(6));
        p.addView(hint, matchWrap());

        SurfaceView sv = new SurfaceView(this);
        int camW = getResources().getDisplayMetrics().widthPixels - dp(32);
        LinearLayout.LayoutParams svp = new LinearLayout.LayoutParams(camW, camW * 3 / 4);
        svp.gravity = android.view.Gravity.CENTER_HORIZONTAL;
        p.addView(sv, svp);
        surfaceView = sv;
        holder = surfaceView.getHolder();
        holder.addCallback(new SurfaceHolder.Callback() {
            @Override public void surfaceCreated(SurfaceHolder h) {
                recvSurfaceReady = true;
                if (!sendMode) startCamera();
            }
            @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int hgt) {}
            @Override public void surfaceDestroyed(SurfaceHolder h) {
                recvSurfaceReady = false;
                if (cameraRunning) stopCamera();
            }
        });

        readyImage = new ImageView(this);
        readyImage.setBackgroundColor(Color.BLACK);
        readyImage.setScaleType(ImageView.ScaleType.FIT_CENTER);
        int rp = Math.min(patternPx, dp(300));
        LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(rp, rp);
        rlp.gravity = android.view.Gravity.CENTER_HORIZONTAL;
        rlp.topMargin = dp(10);
        readyImage.setVisibility(View.GONE);
        p.addView(readyImage, rlp);

        recvFile = new TextView(this);
        recvSize = new TextView(this);
        recvChunks = new TextView(this);
        recvStatus = new TextView(this);
        recvStatus.setTextSize(14);
        recvStatus.setTextColor(Color.parseColor("#1F1C19"));
        recvStatus.setPadding(0, dp(8), 0, dp(8));
        recvProgress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        LinearLayout.LayoutParams prp = matchWrap();
        prp.height = dp(10);
        recvProgressLabel = new TextView(this);
        recvProgressLabel.setTextSize(12);
        recvProgressLabel.setTextColor(Color.parseColor("#6F665A"));

        p.addView(labelRow("File", recvFile));
        p.addView(labelRow("Size", recvSize));
        p.addView(labelRow("Chunks", recvChunks));
        p.addView(recvStatus);
        p.addView(recvProgress, prp);
        p.addView(recvProgressLabel);

        LinearLayout btns = new LinearLayout(this);
        btns.setOrientation(LinearLayout.HORIZONTAL);
        btns.setPadding(0, dp(10), 0, 0);
        recvToggleBtn = new Button(this);
        recvToggleBtn.setText("Start Camera");
        recvToggleBtn.setTextSize(16);
        recvToggleBtn.setOnClickListener(v -> { if (cameraRunning) stopCamera(); else startCamera(); });
        recvResetBtn = new Button(this);
        recvResetBtn.setText("Reset");
        recvResetBtn.setTextSize(16);
        recvResetBtn.setOnClickListener(v -> {
            assembler.reset(); readyFlashed = false; stopAckLoop();
            readyImage.setVisibility(View.GONE); refreshRecv();
        });
        LinearLayout.LayoutParams btp = new LinearLayout.LayoutParams(0, dp(52), 1);
        btns.addView(recvToggleBtn, btp);
        btns.addView(recvResetBtn, btp);
        p.addView(btns, matchWrap());

        return p;
    }

    private LinearLayout labelRow(String key, TextView val) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.HORIZONTAL);
        TextView k = new TextView(this);
        k.setText(key);
        k.setTextSize(12);
        k.setTextColor(Color.parseColor("#9C9487"));
        LinearLayout.LayoutParams kp = new LinearLayout.LayoutParams(dp(56), ViewGroup.LayoutParams.WRAP_CONTENT);
        r.addView(k, kp);
        val.setTextSize(13);
        val.setTextColor(Color.parseColor("#1F1C19"));
        val.setText("—");
        r.addView(val, matchWrap());
        return r;
    }

    private void switchTab(boolean send) {
        sendMode = send;
        sendPanel.setVisibility(send ? View.VISIBLE : View.GONE);
        recvPanel.setVisibility(send ? View.GONE : View.VISIBLE);
        tabSend.setBackgroundColor(send ? Color.parseColor("#BF5A37") : Color.parseColor("#FFFDF8"));
        tabRecv.setBackgroundColor(send ? Color.parseColor("#FFFDF8") : Color.parseColor("#BF5A37"));
        tabSend.setTextColor(send ? Color.WHITE : Color.parseColor("#6F665A"));
        tabRecv.setTextColor(send ? Color.parseColor("#6F665A") : Color.WHITE);
        if (!send) {
            stopSendCamera();
            if (recvSurfaceReady) startCamera();
        } else {
            stopCamera();
            if (sending && sendSurfaceReady) startSendCamera();
        }
    }

    // ---------- Send ----------

    private void pickFile() {
        Intent intent = new Intent(Intent.ACTION_GET_CONTENT);
        intent.setType("*/*");
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        startActivityForResult(intent, REQ_PICK);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != REQ_PICK || resultCode != RESULT_OK || data == null) return;
        Uri uri = data.getData();
        if (uri == null) return;
        // Read and build the frames without freezing the screen for large files.
        sendFrameLabel.setText("Reading file…");
        Thread worker = new Thread(() -> {
            try {
                ByteArrayOutputStream baos = new ByteArrayOutputStream();
                InputStream is = getContentResolver().openInputStream(uri);
                byte[] tmp = new byte[8192];
                int n;
                while ((n = is.read(tmp)) != -1) baos.write(tmp, 0, n);
                is.close();
                byte[] raw = baos.toByteArray();

                String name = "file";
                try {
                    android.database.Cursor c = getContentResolver().query(uri, null, null, null, null);
                    if (c != null && c.moveToFirst()) {
                        int idx = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME);
                        if (idx >= 0) name = c.getString(idx);
                        c.close();
                    }
                } catch (Exception ignored) {}
                if (name == null || name.isEmpty()) name = "file";
                name = name.replace("|", "_");

                // Compress first: smaller stream = fewer frames = faster.
                byte[] stored = raw;
                boolean wasZ = false;
                try {
                    byte[] z = CB.compress(raw);
                    if (z.length < raw.length) { stored = z; wasZ = true; }
                } catch (Exception ignored) {}

                CRC32 crcObj = new CRC32(); crcObj.update(raw);
                sessionID = 1 + (int) (System.currentTimeMillis() % 65534);
                String hdr = name + "|" + raw.length + "|" + (wasZ ? "1" : "0") + "|" + Long.toHexString(crcObj.getValue());
                byte[] hdrBytes = hdr.getBytes("UTF-8");
                ByteArrayOutputStream streamBaos = new ByteArrayOutputStream();
                streamBaos.write((hdrBytes.length >> 8) & 0xFF);
                streamBaos.write(hdrBytes.length & 0xFF);
                streamBaos.write(hdrBytes);
                streamBaos.write(stored);
                byte[] stream = streamBaos.toByteArray();

                int total = (stream.length + CB.PAYLOAD_MAX - 1) / CB.PAYLOAD_MAX;
                if (total == 0) total = 1;

                ArrayList<Bitmap> bitmaps = new ArrayList<>();
                for (int i = 0; i < total; i++) {
                    int s = i * CB.PAYLOAD_MAX;
                    int len = Math.min(CB.PAYLOAD_MAX, stream.length - s);
                    int[] levels = CB.frameLevels(i, total, stream, s, len);
                    bitmaps.add(CB.render(levels));
                }
                Bitmap hello = CB.render(CB.controlLevels(helloPayload(sessionID)));
                final String fileName = name;
                final int fileLen = raw.length;
                final boolean comp = wasZ;
                final int frameTotal = total;

                runOnUiThread(() -> {
                    sendBitmaps = bitmaps;
                    helloBitmap = hello;
                    ackChunks.clear(); ackChunkCount = 0;
                    sendInfo.setText(fileName + " (" + fileLen + " bytes" + (comp ? ", compressed" : "") + ") — " + frameTotal + " frames");
                    startSending();
                });
            } catch (Exception e) {
                runOnUiThread(() -> {
                    sendFrameLabel.setText("Send failed: " + e.getMessage());
                    Toast.makeText(this, "Send failed: " + e.getMessage(), Toast.LENGTH_SHORT).show();
                });
            }
        });
        worker.start();
    }

    private byte[] helloPayload(int sess) {
        return new byte[]{1, (byte) (sess >> 8), (byte) sess};
    }

    private void startSending() {
        if (sendBitmaps.isEmpty()) return;
        sending = true;
        sendLocked = false;
        sendIdx = 0;
        resendCursor = 0;
        lastAckAt = 0;
        cbImage.setVisibility(View.VISIBLE);
        cbImage.setImageBitmap(helloBitmap);
        sendFrameLabel.setText("ATTENTION pattern shown — point the receiver camera at it.");
        missingFrames.clear();
        for (int i = 0; i < sendBitmaps.size(); i++) missingFrames.add(i);
        sortedResend = new ArrayList<>(missingFrames);
        Collections.sort(sortedResend);
        startSendCamera();

        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        sendRunnable = () -> sendTick();
        sendHandler.post(sendRunnable);   // shows HELLO while waiting

        if (readyFallbackRunnable != null) sendHandler.removeCallbacks(readyFallbackRunnable);
        readyFallbackRunnable = this::onReadySeen;
        sendHandler.postDelayed(readyFallbackRunnable, 4000);
    }

    private void sendTick() {
        if (!sending) return;
        if (!sendLocked) {
            // Still showing HELLO. Keep the loop alive so READY can start us.
            cbImage.setImageBitmap(helloBitmap);
            sendHandler.postDelayed(sendRunnable, 120);
            return;
        }
        if (sendIdx < sendBitmaps.size()) {
            cbImage.setImageBitmap(sendBitmaps.get(sendIdx));
            sendFrameLabel.setText("Locked — sending frame " + (sendIdx + 1) + " / " + sendBitmaps.size() + ". Hold still, do not move.");
            sendIdx++;
            sendHandler.postDelayed(sendRunnable, 40); // 25 fps
            return;
        }
        // First pass done. Re-send only the frames the receiver still needs.
        if (missingFrames.isEmpty()) {
            cbImage.setImageBitmap(CB.render(CB.controlLevels(3)));
            sendFrameLabel.setText("Receiver has every frame. Transfer complete.");
            return; // stop the loop; DONE stays on screen
        }
        if (resendCursor >= sortedResend.size() || sortedResend.isEmpty()) {
            // Our work list ran out (or no ACK yet): wait briefly, then refresh from missingFrames.
            sortedResend = new ArrayList<>(missingFrames);
            Collections.sort(sortedResend);
            resendCursor = 0;
            if (sortedResend.isEmpty()) {
                sendFrameLabel.setText("Waiting for the receiver list of missing frames — hold still.");
                sendHandler.postDelayed(sendRunnable, 350);
                return;
            }
        }
        int next = sortedResend.get(resendCursor);
        resendCursor++;
        if (next >= 0 && next < sendBitmaps.size()) {
            cbImage.setImageBitmap(sendBitmaps.get(next));
            sendFrameLabel.setText("Re-sending missing frame " + (next + 1) + " / " + sendBitmaps.size() + ". Hold still.");
        }
        sendHandler.postDelayed(sendRunnable, 40);
    }

    private void onReadySeen() {
        if (sendLocked || sendBitmaps.isEmpty() || !sending) return;
        sendLocked = true;
        resendCursor = 0;
        sendIdx = 0;
        if (readyFallbackRunnable != null) sendHandler.removeCallbacks(readyFallbackRunnable);
        startSendCamera();
    }

    private void onAckSeen(byte[] chunk) {
        if (chunk == null || chunk.length < 7 || (chunk[0] & 0xFF) != 4) return;
        int sess = ((chunk[1] & 0xFF) << 8) | (chunk[2] & 0xFF);
        if (sessionID != 0 && sess != sessionID) return;
        int total = ((chunk[3] & 0xFF) << 8) | (chunk[4] & 0xFF);
        if (total != sendBitmaps.size()) return;
        int idx = chunk[5] & 0xFF;
        int cnt = chunk[6] & 0xFF;
        if (cnt <= 0 || idx < 0 || idx >= cnt) return;
        ackChunks.put(idx, Arrays.copyOfRange(chunk, 7, chunk.length));
        ackChunkCount = cnt;
        lastAckAt = System.currentTimeMillis();
        if (ackChunks.size() < cnt) return;
        int bitmapLen = (total + 7) / 8;
        byte[] bits = new byte[bitmapLen];
        for (int c = 0; c < cnt; c++) {
            byte[] s = ackChunks.get(c);
            if (s == null) return;
            int off = c * (CB.PAYLOAD_MAX - 7);
            int len = Math.min(s.length, bitmapLen - off);
            if (len > 0) System.arraycopy(s, 0, bits, off, len);
        }
        Set<Integer> m = new HashSet<>();
        for (int i = 0; i < total; i++) {
            int bi = i / 8;
            if (bi < bits.length && ((bits[bi] >> (7 - (i % 8))) & 1) == 1) m.add(i);
        }
        missingFrames = m;
        ArrayList<Integer> sorted = new ArrayList<>(m);
        Collections.sort(sorted);
        sortedResend = sorted;
        resendCursor = 0;
        sendFrameLabel.setText("Receiver still needs " + m.size() + " frames. Re-sending only those — hold still.");
    }

    private void onDoneSeen() {
        if (!sending) return;
        sending = false;
        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        if (readyFallbackRunnable != null) sendHandler.removeCallbacks(readyFallbackRunnable);
        stopSendCamera();
        cbImage.setImageBitmap(CB.render(CB.controlLevels(3)));
        cbImage.setVisibility(View.VISIBLE);
        sendFrameLabel.setText("Receiver confirmed: complete.");
    }

    private void stopSending() {
        sending = false;
        sendLocked = false;
        stopSendCamera();
        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        if (readyFallbackRunnable != null) sendHandler.removeCallbacks(readyFallbackRunnable);
        cbImage.setVisibility(View.GONE);
        sendFrameLabel.setText("Pick a file to start.");
    }

    // ---------- Sender camera (reads READY/ACK/DONE back) ----------

    private void startSendCamera() {
        if (sendCameraRunning) return;
        if (!sendSurfaceReady) return;
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, REQ_CAM);
            return;
        }
        if (sendHolder == null || sendHolder.getSurface() == null || !sendHolder.getSurface().isValid()) return;
        try {
            sendCamera = Camera.open();
            Camera.Parameters params = sendCamera.getParameters();
            Camera.Size size = pickPreviewSize(params);
            params.setPreviewSize(size.width, size.height);
            params.setPreviewFormat(android.graphics.ImageFormat.NV21);
            sendCamera.setParameters(params);
            sendCamera.setDisplayOrientation(90);

            // Thread and flag first, so no early frame is dropped.
            sendDecodeThread = new HandlerThread("send-decode");
            sendDecodeThread.start();
            sendDecodeHandler = new Handler(sendDecodeThread.getLooper());
            decodingSend = false;
            sendCameraRunning = true;

            sendCamera.setPreviewDisplay(sendHolder);
            sendCamera.setPreviewCallback((data, cam) -> {
                if (!sendCameraRunning || sendDecodeHandler == null || decodingSend) return;
                decodingSend = true;
                Camera.Size sz = cam.getParameters().getPreviewSize();
                final byte[] fr = data; final int w = sz.width, h = sz.height;
                sendDecodeHandler.post(() -> {
                    try { decodeSendFrame(fr, w, h); } finally { decodingSend = false; }
                });
            });
            sendCamera.startPreview();
        } catch (Exception e) {
            sendCameraRunning = false;
            Toast.makeText(this, "Send camera error: " + e.getMessage(), Toast.LENGTH_SHORT).show();
        }
    }

    private void stopSendCamera() {
        if (!sendCameraRunning) return;
        sendCameraRunning = false;
        try {
            if (sendCamera != null) {
                sendCamera.setPreviewCallback(null);
                sendCamera.stopPreview();
                sendCamera.release();
            }
        } catch (Exception ignored) {}
        sendCamera = null;
        if (sendDecodeThread != null) { sendDecodeThread.quitSafely(); sendDecodeThread = null; sendDecodeHandler = null; }
    }

    private void decodeSendFrame(byte[] data, int w, int h) {
        try {
            CB.Parsed p = CB.decodeNV21(data, w, h);
            if (p == null) return;
            runOnUiThread(() -> {
                if (p.control == 2) onReadySeen();
                else if (p.control == 4) onAckSeen(p.chunk);
                else if (p.control == 3) onDoneSeen();
            });
        } catch (Exception ignored) {}
    }

    // ---------- Receive / Camera ----------

    private void startCamera() {
        if (cameraRunning) return;
        if (!recvSurfaceReady) return;
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, REQ_CAM);
            return;
        }
        if (holder == null || holder.getSurface() == null || !holder.getSurface().isValid()) return;
        try {
            camera = Camera.open();
            Camera.Parameters params = camera.getParameters();
            Camera.Size size = pickPreviewSize(params);
            params.setPreviewSize(size.width, size.height);
            params.setPreviewFormat(android.graphics.ImageFormat.NV21);
            camera.setParameters(params);
            camera.setDisplayOrientation(90);

            decodeThread = new HandlerThread("decode");
            decodeThread.start();
            decodeHandler = new Handler(decodeThread.getLooper());
            decodingRecv = false;
            cameraRunning = true;

            camera.setPreviewDisplay(holder);
            camera.setPreviewCallback(this);
            camera.startPreview();
            recvToggleBtn.setText("Stop Camera");
        } catch (Exception e) {
            cameraRunning = false;
            Toast.makeText(this, "Camera error: " + e.getMessage(), Toast.LENGTH_SHORT).show();
        }
    }

    private Camera.Size pickPreviewSize(Camera.Parameters params) {
        // Prefer a size close to 640x480, but never below 480 wide (decode needs detail).
        Camera.Size best = params.getSupportedPreviewSizes().get(0);
        long bestDiff = Long.MAX_VALUE;
        for (Camera.Size s : params.getSupportedPreviewSizes()) {
            if (s.width < 480) continue;
            long diff = Math.abs((long) s.width * s.height - 640L * 480L);
            if (diff < bestDiff) { bestDiff = diff; best = s; }
        }
        return best;
    }

    private void stopCamera() {
        if (!cameraRunning) return;
        cameraRunning = false;
        try {
            if (camera != null) {
                camera.setPreviewCallback(null);
                camera.stopPreview();
                camera.release();
            }
        } catch (Exception ignored) {}
        camera = null;
        if (decodeThread != null) { decodeThread.quitSafely(); decodeThread = null; decodeHandler = null; }
        if (recvToggleBtn != null) recvToggleBtn.setText("Start Camera");
    }

    @Override
    public void onPreviewFrame(byte[] data, Camera cam) {
        if (!cameraRunning || decodingRecv || decodeHandler == null) return;
        decodingRecv = true;
        Camera.Size size = cam.getParameters().getPreviewSize();
        final byte[] frame = data;
        final int w = size.width;
        final int h = size.height;
        decodeHandler.post(() -> {
            try { decodeFrame(frame, w, h); } finally { decodingRecv = false; }
        });
    }

    private void decodeFrame(byte[] data, int w, int h) {
        try {
            CB.Parsed p = CB.decodeNV21(data, w, h);
            if (p != null) {
                runOnUiThread(() -> {
                    if (p.control == 1) {
                        if (p.chunk != null && p.chunk.length >= 3) {
                            assembler.sessionID = ((p.chunk[1] & 0xFF) << 8) | (p.chunk[2] & 0xFF);
                        }
                        if (!readyFlashed) {
                            readyFlashed = true;
                            readyImage.setImageBitmap(CB.render(CB.controlLevels(2)));
                            readyImage.setVisibility(View.VISIBLE);
                            recvStatus.setText("Locked on — hold still, do not move.");
                            startAckLoop();
                        }
                    } else if (p.control == 3) {
                        stopAckLoop();
                        readyImage.setVisibility(View.GONE);
                        readyFlashed = false;
                    } else if (p.control == 0) {
                        assembler.ingest(p);
                        if (assembler.totalFrames > 0 && !readyFlashed) {
                            readyFlashed = true;
                            readyImage.setImageBitmap(CB.render(CB.controlLevels(2)));
                            readyImage.setVisibility(View.VISIBLE);
                            startAckLoop();
                        }
                        if (assembler.done) {
                            stopAckLoop();
                            readyImage.setImageBitmap(CB.render(CB.controlLevels(3)));
                            readyImage.setVisibility(View.VISIBLE);
                            readyFlashed = false;
                        }
                    }
                    refreshRecv();
                });
            }
        } catch (Exception ignored) {}
    }

    // ---------- ColorBurst assembler ----------

    static class CBAssembler {
        String name;
        long origSize;
        boolean wasZ;
        long crc;
        boolean hasMeta = false;
        int totalFrames = 0;
        Map<Integer, byte[]> chunks = new HashMap<>();
        boolean done = false;
        String error;
        byte[] savedData;
        boolean saveHandled = false;
        long lastNewFrameAt = 0;
        int sessionID = 0;

        void reset() {
            name = null; origSize = 0; wasZ = false; crc = 0; hasMeta = false;
            totalFrames = 0; chunks.clear(); done = false; error = null; savedData = null; saveHandled = false; lastNewFrameAt = 0; sessionID = 0;
        }

        void ingest(CB.Parsed p) {
            if (done) return;
            if (totalFrames == 0) totalFrames = p.total;
            if (p.seq < 0 || p.seq >= totalFrames) return;
            if (!chunks.containsKey(p.seq)) {
                chunks.put(p.seq, p.chunk);
                lastNewFrameAt = System.currentTimeMillis();
            }
            tryFinish();
        }

        void tryFinish() {
            if (totalFrames <= 0 || chunks.size() != totalFrames) return;
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            for (int i = 0; i < totalFrames; i++) {
                byte[] c = chunks.get(i);
                if (c == null) return;
                baos.write(c, 0, c.length);
            }
            byte[] stream = baos.toByteArray();
            if (stream.length < 2) return;
            int hl = ((stream[0] & 0xFF) << 8) | (stream[1] & 0xFF);
            if (stream.length < 2 + hl) { error = "Bad stream header"; return; }
            String hs;
            try { hs = new String(stream, 2, hl, "UTF-8"); } catch (Exception e) { error = "Bad stream header"; return; }
            String[] parts = hs.split("\\|", -1);
            if (parts.length < 4) { error = "Bad stream header"; return; }
            name = parts[0];
            try {
                origSize = Long.parseLong(parts[1]);
                wasZ = parts[2].equals("1");
                crc = Long.parseLong(parts[3], 16);
            } catch (Exception e) { error = "Bad stream header"; return; }
            hasMeta = true;
            int storedLen = stream.length - (2 + hl);
            byte[] stored = new byte[storedLen];
            System.arraycopy(stream, 2 + hl, stored, 0, storedLen);
            byte[] raw;
            if (wasZ) {
                raw = CB.decompress(stored, (int) origSize);
            } else {
                raw = stored;
            }
            CRC32 c = new CRC32(); c.update(raw);
            if (c.getValue() != crc) { error = "Checksum mismatch"; return; }
            savedData = raw;
            done = true;
        }
    }

    private void startAckLoop() {
        stopAckLoop();
        final boolean[] flip = {false};
        ackRunnable = () -> {
            java.util.List<byte[]> payloads = ackPayloads();
            if (payloads.isEmpty()) return;
            byte[] pl = payloads.get(flip[0] && payloads.size() > 1 ? 1 : 0);
            readyImage.setImageBitmap(CB.render(CB.controlLevels(pl)));
            readyImage.setVisibility(View.VISIBLE);
            flip[0] = !flip[0];
            sendHandler.postDelayed(ackRunnable, 350);
        };
        sendHandler.post(ackRunnable);
    }

    private void stopAckLoop() {
        if (ackRunnable != null) { sendHandler.removeCallbacks(ackRunnable); ackRunnable = null; }
    }

    private java.util.List<byte[]> ackPayloads() {
        java.util.List<byte[]> out = new ArrayList<>();
        if (assembler.totalFrames <= 0) return out;
        int total = assembler.totalFrames;
        int bitmapLen = (total + 7) / 8;
        byte[] bits = new byte[bitmapLen];
        for (int i = 0; i < total; i++) {
            if (!assembler.chunks.containsKey(i)) bits[i / 8] |= (byte) (1 << (7 - (i % 8)));
        }
        int slice = CB.PAYLOAD_MAX - 7;
        int count = (bitmapLen + slice - 1) / slice;
        for (int c = 0; c < count; c++) {
            int start = c * slice;
            int len = Math.min(slice, bitmapLen - start);
            byte[] pl = new byte[7 + len];
            pl[0] = 4;
            pl[1] = (byte) (assembler.sessionID >> 8); pl[2] = (byte) assembler.sessionID;
            pl[3] = (byte) (total >> 8); pl[4] = (byte) total;
            pl[5] = (byte) c; pl[6] = (byte) count;
            System.arraycopy(bits, start, pl, 7, len);
            out.add(pl);
        }
        return out;
    }

    private void refreshRecv() {
        if (assembler.hasMeta) {
            recvFile.setText(assembler.name);
            recvSize.setText(assembler.origSize + " bytes");
            recvChunks.setText(String.valueOf(assembler.totalFrames));
        } else {
            recvFile.setText("—");
            recvSize.setText("—");
            recvChunks.setText("—");
        }
        recvProgress.setMax(assembler.totalFrames == 0 ? 1 : assembler.totalFrames);
        recvProgress.setProgress(assembler.chunks.size());
        recvProgressLabel.setText(assembler.chunks.size() + " / " + assembler.totalFrames + " frames");
        if (assembler.done) {
            recvStatus.setText("Complete — saved to Downloads");
            if (!assembler.saveHandled) {
                assembler.saveHandled = true;
                saveReceived(assembler.savedData, assembler.name);
            }
        } else if (assembler.error != null) {
            recvStatus.setText(assembler.error);
        } else if (assembler.totalFrames > 0) {
            if (System.currentTimeMillis() - assembler.lastNewFrameAt > 2500) {
                recvStatus.setText("Paused — you moved away. Point the camera at the pattern again. Nothing is lost; it will continue.");
            } else {
                recvStatus.setText("Receiving… keep the pattern in frame. Hold still, do not move.");
            }
        } else {
            recvStatus.setText("Waiting for a ColorBurst pattern…");
        }
    }

    private void saveReceived(byte[] data, String name) {
        try {
            String safe = name.replaceAll("[\\\\/:*?\"<>|]", "_");
            if (safe.isEmpty()) safe = "received_file";
            ContentValues cv = new ContentValues();
            cv.put(MediaStore.Downloads.DISPLAY_NAME, safe);
            cv.put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream");
            cv.put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS);
            Uri uri = getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, cv);
            if (uri == null) throw new Exception("MediaStore insert failed");
            OutputStream os = getContentResolver().openOutputStream(uri);
            os.write(data);
            os.close();
            Toast.makeText(this, "Saved to Downloads: " + safe, Toast.LENGTH_LONG).show();
        } catch (Exception e) {
            try {
                File dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                if (dir == null) dir = getFilesDir();
                File out = new File(dir, name);
                FileOutputStream fos = new FileOutputStream(out);
                fos.write(data);
                fos.close();
                Toast.makeText(this, "Saved: " + out.getAbsolutePath(), Toast.LENGTH_LONG).show();
            } catch (Exception e2) {
                Toast.makeText(this, "Save failed: " + e2.getMessage(), Toast.LENGTH_SHORT).show();
            }
        }
    }

    private Handler refreshHandler = new Handler(android.os.Looper.getMainLooper());
    private Runnable refreshRunnable = new Runnable() {
        @Override
        public void run() {
            if (!sendMode) refreshRecv();
            refreshHandler.postDelayed(this, 500);
        }
    };

    @Override
    protected void onResume() {
        super.onResume();
        refreshHandler.removeCallbacks(refreshRunnable);
        refreshHandler.post(refreshRunnable);
    }
    @Override
    protected void onPause() {
        super.onPause();
        refreshHandler.removeCallbacks(refreshRunnable);
        stopCamera();
        stopSendCamera();
        // Keep the send loop state, but the pattern stops. Restart on resume press.
        if (sendHandler != null && sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        if (readyFallbackRunnable != null) sendHandler.removeCallbacks(readyFallbackRunnable);
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_CAM) {
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                if (!sendMode) startCamera();
                else if (sending) startSendCamera();
            }
        }
    }
}
