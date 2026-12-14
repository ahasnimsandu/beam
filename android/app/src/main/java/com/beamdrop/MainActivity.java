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
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.zip.CRC32;

public class MainActivity extends Activity implements SurfaceHolder.Callback, Camera.PreviewCallback {

    private static final int REQ_CAM = 1;
    private static final int REQ_PICK = 2;

    private boolean sendMode = true;
    private boolean sending = false;

    // Send state: pre-rendered ColorBurst frames cycling
    private ArrayList<Bitmap> sendBitmaps = new ArrayList<>();
    private int sendIdx = 0;
    private Handler sendHandler = new Handler(android.os.Looper.getMainLooper());
    private Runnable sendRunnable;
    private ImageView cbImage;
    private TextView sendInfo;
    private TextView sendFrameLabel;
    private Bitmap helloBitmap;
    private boolean sendLocked = false;
    private int sessionID = 0;
    private Set<Integer> missingFrames = new HashSet<>();

    // Receive state
    private Camera camera;
    private SurfaceView surfaceView;
    private SurfaceHolder holder;
    private HandlerThread decodeThread;
    private Handler decodeHandler;
    private CBAssembler assembler = new CBAssembler();
    private TextView recvStatus;
    private TextView recvFile;
    private TextView recvSize;
    private TextView recvChunks;
    private TextView recvProgressLabel;
    private ProgressBar recvProgress;
    private boolean cameraRunning = false;
    private ImageView readyImage;
    private boolean readyFlashed = false;
    private Runnable ackRunnable;
    // Sender camera (reads ACK/DONE back while sending)
    private Camera sendCamera;
    private SurfaceView sendSurfaceView;
    private SurfaceHolder sendHolder;
    private HandlerThread sendDecodeThread;
    private Handler sendDecodeHandler;
    private boolean sendCameraRunning = false;

    private LinearLayout root;
    private LinearLayout sendPanel;
    private LinearLayout recvPanel;
    private Button tabSend;
    private Button tabRecv;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        buildUI();
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, REQ_CAM);
        }
    }

    private void buildUI() {
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(24, 24, 24, 24);
        root.setBackgroundColor(Color.parseColor("#F7F3EB"));

        TextView title = new TextView(this);
        title.setText("Beam");
        title.setTextSize(24);
        title.setTextColor(Color.parseColor("#1F1C19"));
        root.addView(title);

        TextView sub = new TextView(this);
        sub.setText("Share files through a living colour-dot pattern. No QR, no Wi-Fi — camera only.");
        sub.setTextSize(13);
        sub.setTextColor(Color.parseColor("#6F665A"));
        root.addView(sub);

        LinearLayout tabs = new LinearLayout(this);
        tabs.setOrientation(LinearLayout.HORIZONTAL);
        tabs.setPadding(0, 16, 0, 16);
        tabSend = new Button(this); tabSend.setText("Send");
        tabRecv = new Button(this); tabRecv.setText("Receive");
        tabs.addView(tabSend, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        tabs.addView(tabRecv, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        root.addView(tabs);
        tabSend.setOnClickListener(v -> switchTab(true));
        tabRecv.setOnClickListener(v -> switchTab(false));

        sendPanel = buildSendPanel();
        recvPanel = buildRecvPanel();
        root.addView(sendPanel);
        root.addView(recvPanel);

        ScrollView sv = new ScrollView(this);
        sv.addView(root);
        setContentView(sv);

        switchTab(true);
    }

    private LinearLayout buildSendPanel() {
        LinearLayout p = new LinearLayout(this);
        p.setOrientation(LinearLayout.VERTICAL);

        Button choose = new Button(this);
        choose.setText("Choose File…");
        choose.setOnClickListener(v -> pickFile());
        p.addView(choose);

        cbImage = new ImageView(this);
        cbImage.setBackgroundColor(Color.BLACK);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(600, 600);
        lp.topMargin = 16;
        p.addView(cbImage, lp);

        sendSurfaceView = new SurfaceView(this);
        sendSurfaceView.setLayoutParams(new LinearLayout.LayoutParams(300, 300));
        sendHolder = sendSurfaceView.getHolder();
        p.addView(sendSurfaceView);

        sendFrameLabel = new TextView(this);
        sendFrameLabel.setTextSize(11);
        sendFrameLabel.setTextColor(Color.parseColor("#9C9487"));
        p.addView(sendFrameLabel);

        sendInfo = new TextView(this);
        sendInfo.setTextSize(12);
        sendInfo.setTextColor(Color.parseColor("#6F665A"));
        p.addView(sendInfo);

        Button stop = new Button(this);
        stop.setText("Stop");
        stop.setOnClickListener(v -> stopSending());
        p.addView(stop);

        return p;
    }

    private LinearLayout buildRecvPanel() {
        LinearLayout p = new LinearLayout(this);
        p.setOrientation(LinearLayout.VERTICAL);

        SurfaceView sv = new SurfaceView(this);
        sv.setLayoutParams(new LinearLayout.LayoutParams(300, 300));
        p.addView(sv);
        surfaceView = sv;
        holder = surfaceView.getHolder();
        holder.addCallback(this);

        recvFile = new TextView(this);
        recvSize = new TextView(this);
        recvChunks = new TextView(this);
        recvStatus = new TextView(this);
        recvProgress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        recvProgressLabel = new TextView(this);

        readyImage = new ImageView(this);
        readyImage.setBackgroundColor(Color.BLACK);
        LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(180, 180);
        readyImage.setVisibility(View.GONE);
        p.addView(readyImage, rlp);

        p.addView(labelRow("File", recvFile));
        p.addView(labelRow("Size", recvSize));
        p.addView(labelRow("Chunks", recvChunks));
        p.addView(recvStatus);
        p.addView(recvProgress);
        p.addView(recvProgressLabel);

        Button reset = new Button(this);
        reset.setText("Reset");
        reset.setOnClickListener(v -> { assembler.reset(); readyFlashed = false; stopAckLoop(); readyImage.setVisibility(View.GONE); refreshRecv(); });
        p.addView(reset);

        return p;
    }

    private LinearLayout labelRow(String key, TextView val) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.HORIZONTAL);
        TextView k = new TextView(this);
        k.setText(key);
        k.setTextSize(11);
        k.setTextColor(Color.parseColor("#9C9487"));
        r.addView(k);
        r.addView(val);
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
        if (!send) startCamera();
        else stopCamera();
    }

    // ---------- Send ----------

    private void pickFile() {
        Intent intent = new Intent(Intent.ACTION_GET_CONTENT);
        intent.setType("*/*");
        startActivityForResult(intent, REQ_PICK);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_PICK && resultCode == RESULT_OK && data != null) {
            Uri uri = data.getData();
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
                String hdr = name + "|" + raw.length + "|" + (wasZ ? "1" : "0") + "|" + Long.toHexString(crcObj.getValue()) + "|" + (System.currentTimeMillis() & 0xFFFF);
                sessionID = (int) (System.currentTimeMillis() & 0xFFFF);
                byte[] hdrBytes = hdr.getBytes("UTF-8");
                ByteArrayOutputStream streamBaos = new ByteArrayOutputStream();
                streamBaos.write((hdrBytes.length >> 8) & 0xFF);
                streamBaos.write(hdrBytes.length & 0xFF);
                streamBaos.write(hdrBytes);
                streamBaos.write(stored);
                byte[] stream = streamBaos.toByteArray();

                int total = (stream.length + CB.PAYLOAD_MAX - 1) / CB.PAYLOAD_MAX;
                if (total == 0) total = 1;

                sendBitmaps.clear();
                for (int i = 0; i < total; i++) {
                    int s = i * CB.PAYLOAD_MAX;
                    int len = Math.min(CB.PAYLOAD_MAX, stream.length - s);
                    int[] levels = CB.frameLevels(i, total, stream, s, len);
                    sendBitmaps.add(CB.render(levels));
                }
                helloBitmap = CB.render(CB.controlLevels(helloPayload(sessionID)));
                sendInfo.setText(name + " (" + raw.length + " bytes" + (wasZ ? ", compressed" : "") + ") — " + total + " frames");
                sendLocked = false;
                startSending();
            } catch (Exception e) {
                Toast.makeText(this, "Send failed: " + e.getMessage(), Toast.LENGTH_SHORT).show();
            }
        }
    }

    private byte[] helloPayload(int sess) {
        return new byte[]{1, (byte) (sess >> 8), (byte) sess};
    }


    private void startSending() {
        if (sendBitmaps.isEmpty()) return;
        sending = true;
        sendIdx = 0;
        cbImage.setImageBitmap(helloBitmap);
        sendFrameLabel.setText("ATTENTION pattern shown — point the receiver camera at it.");
        missingFrames.clear();
        for (int i = 0; i < sendBitmaps.size(); i++) missingFrames.add(i);
        startSendCamera();
        sendRunnable = new Runnable() {
            @Override
            public void run() {
                if (!sending || !sendLocked) return;
                if (sendIdx > sendBitmaps.size()) {
                    // First pass done. Re-send only the missing frames (selective repeat).
                    if (missingFrames.isEmpty()) {
                        cbImage.setImageBitmap(CB.render(CB.controlLevels(3)));
                        sendFrameLabel.setText("Receiver has every frame. Transfer complete.");
                        return;
                    }
                    int next = -1;
                    for (int m : missingFrames) { next = m; break; }
                    if (next < 0) return;
                    cbImage.setImageBitmap(sendBitmaps.get(next));
                    sendFrameLabel.setText("Re-sending missing frame " + (next + 1) + " / " + sendBitmaps.size() + ". Hold still.");
                    sendHandler.postDelayed(this, 40);
                    return;
                }
                if (sendIdx >= sendBitmaps.size()) {
                    cbImage.setImageBitmap(CB.render(CB.controlLevels(3)));
                    sendFrameLabel.setText("Waiting for the receiver list of missing frames — hold still.");
                    sendHandler.postDelayed(this, 350);
                    return;
                }
                cbImage.setImageBitmap(sendBitmaps.get(sendIdx));
                sendFrameLabel.setText("Locked — sending frame " + (sendIdx + 1) + " / " + sendBitmaps.size() + ". Hold still, do not move.");
                sendIdx++;
                sendHandler.postDelayed(this, 40); // 25 fps
            }
        };
        sendHandler.post(sendRunnable);
        // Fallback: start after a short ATTENTION pause if no READY flash arrives.
        sendHandler.postDelayed(() -> onReadySeen(), 4000);
    }

    /** Called when this device, acting as receiver, sees a READY flash from the other side. */
    private void onReadySeen() {
        if (sendLocked || sendBitmaps.isEmpty()) return;
        sendLocked = true;
        startSendCamera();
        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        sendHandler.post(sendRunnable);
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
        ackChunks.put(idx, java.util.Arrays.copyOfRange(chunk, 7, chunk.length));
        ackChunkCount = cnt;
        if (ackChunks.size() < cnt) return;
        int bitmapLen = (total + 7) / 8;
        byte[] bits = new byte[bitmapLen];
        for (int c = 0; c < cnt; c++) {
            byte[] s = ackChunks.get(c);
            if (s == null) return;
            System.arraycopy(s, 0, bits, c * (CB.PAYLOAD_MAX - 7), Math.min(s.length, bitmapLen - c * (CB.PAYLOAD_MAX - 7)));
        }
        Set<Integer> m = new HashSet<>();
        for (int i = 0; i < total; i++) {
            int bi = i / 8;
            if (bi < bits.length && ((bits[bi] >> (7 - (i % 8))) & 1) == 1) m.add(i);
        }
        missingFrames = m;
        sendFrameLabel.setText("Receiver still needs " + m.size() + " frames. Re-sending only those — hold still.");
    }

    private final Map<Integer, byte[]> ackChunks = new HashMap<>();
    private int ackChunkCount = 0;

    private void onDoneSeen() {
        sending = false;
        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
        cbImage.setImageBitmap(CB.render(CB.controlLevels(3)));
        sendFrameLabel.setText("Receiver confirmed: complete.");
    }

    private void stopSending() {
        sending = false;
        sendLocked = false;
        stopSendCamera();
        if (sendRunnable != null) sendHandler.removeCallbacks(sendRunnable);
    }

    // ---------- Sender camera (reads ACK/DONE/READY back) ----------

    private void startSendCamera() {
        if (sendCameraRunning) return;
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return;
        if (sendHolder == null || sendHolder.getSurface() == null || !sendHolder.getSurface().isValid()) return;
        try {
            sendCamera = Camera.open();
            Camera.Parameters params = sendCamera.getParameters();
            Camera.Size size = pickPreviewSize(params);
            params.setPreviewSize(size.width, size.height);
            params.setPreviewFormat(android.graphics.ImageFormat.NV21);
            sendCamera.setParameters(params);
            sendCamera.setDisplayOrientation(90);
            sendCamera.setPreviewDisplay(sendHolder);
            sendCamera.setPreviewCallback((data, cam) -> {
                if (!sendCameraRunning || sendDecodeHandler == null) return;
                Camera.Size sz = cam.getParameters().getPreviewSize();
                final byte[] fr = data; final int w = sz.width, h = sz.height;
                sendDecodeHandler.post(() -> decodeSendFrame(fr, w, h));
            });
            sendCamera.startPreview();
            sendDecodeThread = new HandlerThread("send-decode");
            sendDecodeThread.start();
            sendDecodeHandler = new Handler(sendDecodeThread.getLooper());
        } catch (Exception e) {
            Toast.makeText(this, "Send camera error: " + e.getMessage(), Toast.LENGTH_SHORT).show();
        }
    }

    private void stopSendCamera() {
        if (!sendCameraRunning) return;
        sendCameraRunning = false;
        try {
            sendCamera.setPreviewCallback(null);
            sendCamera.stopPreview();
            sendCamera.release();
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
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return;
        if (holder.getSurface() == null || !holder.getSurface().isValid()) return;
        try {
            camera = Camera.open();
            Camera.Parameters params = camera.getParameters();
            Camera.Size size = pickPreviewSize(params);
            params.setPreviewSize(size.width, size.height);
            params.setPreviewFormat(android.graphics.ImageFormat.NV21);
            camera.setParameters(params);
            camera.setDisplayOrientation(90);
            camera.setPreviewDisplay(holder);
            camera.setPreviewCallback(this);
            camera.startPreview();
            cameraRunning = true;
            decodeThread = new HandlerThread("decode");
            decodeThread.start();
            decodeHandler = new Handler(decodeThread.getLooper());
        } catch (Exception e) {
            Toast.makeText(this, "Camera error: " + e.getMessage(), Toast.LENGTH_SHORT).show();
        }
    }

    private Camera.Size pickPreviewSize(Camera.Parameters params) {
        // Prefer a moderate size close to 4:3 so decode stays fast.
        Camera.Size best = params.getSupportedPreviewSizes().get(0);
        long bestDiff = Long.MAX_VALUE;
        for (Camera.Size s : params.getSupportedPreviewSizes()) {
            long diff = Math.abs((long) s.width * s.height - 640L * 480L);
            if (diff < bestDiff) { bestDiff = diff; best = s; }
        }
        return best;
    }

    private void stopCamera() {
        if (!cameraRunning) return;
        cameraRunning = false;
        try {
            camera.setPreviewCallback(null);
            camera.stopPreview();
            camera.release();
        } catch (Exception ignored) {}
        camera = null;
        if (decodeThread != null) { decodeThread.quitSafely(); decodeThread = null; decodeHandler = null; }
    }

    @Override
    public void onPreviewFrame(byte[] data, Camera camera) {
        if (!cameraRunning || assembler.done) return;
        Camera.Parameters params = camera.getParameters();
        Camera.Size size = params.getPreviewSize();
        final byte[] frame = data;
        final int w = size.width;
        final int h = size.height;
        if (decodeHandler != null) {
            decodeHandler.post(() -> decodeFrame(frame, w, h));
        }
    }

    private void decodeFrame(byte[] data, int w, int h) {
        try {
            CB.Parsed p = CB.decodeNV21(data, w, h);
            if (p != null) {
                runOnUiThread(() -> {
                    if (p.control == 1) {
                        // Sender is showing ATTENTION. Learn the session id, answer READY.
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
                        onReadySeen();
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
                        }
                    }
                    refreshRecv();
                });
            }
        } catch (Exception ignored) {
        }
    }

    @Override
    public void surfaceCreated(SurfaceHolder holder) {
        if (!sendMode) startCamera();
    }
    @Override
    public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {}
    @Override
    public void surfaceDestroyed(SurfaceHolder holder) { stopCamera(); }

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
            totalFrames = 0; chunks.clear(); done = false; error = null; savedData = null; saveHandled = false; lastNewFrameAt = 0;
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
            if (!cameraRunning && !readyFlashed) return;
            java.util.List<byte[]> payloads = ackPayloads();
            if (payloads.isEmpty()) return;
            byte[] p = payloads.get(flip[0] ? (payloads.size() > 1 ? 1 : 0) : 0);
            readyImage.setImageBitmap(CB.render(CB.controlLevels(p)));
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
            byte[] p = new byte[7 + len];
            p[0] = 4;
            p[1] = (byte) (assembler.sessionID >> 8); p[2] = (byte) assembler.sessionID;
            p[3] = (byte) (total >> 8); p[4] = (byte) total;
            p[5] = (byte) c; p[6] = (byte) count;
            System.arraycopy(bits, start, p, 7, len);
            out.add(p);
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
            // Fallback: app-private external files dir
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
        refreshHandler.post(refreshRunnable);
    }
    @Override
    protected void onPause() {
        super.onPause();
        refreshHandler.removeCallbacks(refreshRunnable);
        stopCamera();
        stopSending();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_CAM) {
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                if (!sendMode) startCamera();
            }
        }
    }
}
