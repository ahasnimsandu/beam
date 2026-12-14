package com.beamdrop;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;

import java.io.ByteArrayOutputStream;
import java.util.zip.CRC32;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

/**
 * ColorBurst v2 (turbo): 36x36 colour-dot grid.
 * Each dot is one of 1024 colours: value v (0..1023) -> (v/144, (v/12)%12, v%12) at 12 levels each.
 * Finder blocks: 3x3 at each corner (red, green, blue, yellow).
 * Frame bytes: [magic 'C','B'][seq u16][total u16][len u16][payload][crc32 u32], zero padded.
 */
public class CB {
    public static final int COLS = 36;
    public static final int ROWS = 36;
    public static final int FINDER = 3;
    public static final int DATA_CELLS = COLS * ROWS - 4 * FINDER * FINDER; // 1260
    public static final int BYTES_PER_FRAME = (DATA_CELLS * 10) / 8;          // 1575
    public static final int PAYLOAD_MAX = BYTES_PER_FRAME - 12;

    static boolean isFinder(int col, int row) {
        return (col < FINDER && row < FINDER)
            || (col >= COLS - FINDER && row < FINDER)
            || (col < FINDER && row >= ROWS - FINDER)
            || (col >= COLS - FINDER && row >= ROWS - FINDER);
    }

    static int finderCorner(int col, int row) {
        if (col < FINDER && row < FINDER) return 0;
        if (col >= COLS - FINDER && row < FINDER) return 1;
        if (col < FINDER && row >= ROWS - FINDER) return 2;
        if (col >= COLS - FINDER && row >= ROWS - FINDER) return 3;
        return -1;
    }

    static int crc32(byte[] d, int off, int len) {
        CRC32 c = new CRC32(); c.update(d, off, len);
        return (int) c.getValue();
    }

    public static byte[] compress(byte[] in) {
        Deflater def = new Deflater(Deflater.BEST_SPEED);
        def.setInput(in); def.finish();
        ByteArrayOutputStream baos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        while (!def.finished()) {
            int n = def.deflate(buf);
            if (n <= 0) break;
            baos.write(buf, 0, n);
        }
        def.end();
        return baos.toByteArray();
    }

    public static byte[] decompress(byte[] in, int expected) {
        Inflater inf = new Inflater();
        inf.setInput(in);
        ByteArrayOutputStream baos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        try {
            while (!inf.finished()) {
                int n = inf.inflate(buf);
                if (n == 0) break;
                baos.write(buf, 0, n);
            }
        } catch (Exception ignored) {}
        inf.end();
        return baos.toByteArray();
    }

    /** Build the 1575-byte frame and pack it into per-cell levels (R,G,B each 0..11). */
    public static int[] frameLevels(int seq, int total, byte[] chunk, int chunkOff, int chunkLen) {
        byte[] f = new byte[BYTES_PER_FRAME];
        f[0] = 0x43; f[1] = 0x42;
        f[2] = (byte) (seq >> 8); f[3] = (byte) seq;
        f[4] = (byte) (total >> 8); f[5] = (byte) total;
        f[6] = (byte) (chunkLen >> 8); f[7] = (byte) chunkLen;
        System.arraycopy(chunk, chunkOff, f, 8, chunkLen);
        int c = crc32(f, 0, 8 + chunkLen);
        int o = 8 + chunkLen;
        f[o] = (byte) (c >> 24); f[o + 1] = (byte) (c >> 16); f[o + 2] = (byte) (c >> 8); f[o + 3] = (byte) c;
        // pack bytes -> 10-bit groups -> 3 base-12 digits
        int[] lv = new int[DATA_CELLS * 3];
        int li = 0, acc = 0, accBits = 0, bi = 0;
        while (li < lv.length) {
            while (accBits < 10 && bi < f.length) { acc = (acc << 8) | (f[bi++] & 0xFF); accBits += 8; }
            if (accBits < 10) { acc <<= (10 - accBits); accBits = 10; }
            int shift = accBits - 10;
            int v = (acc >> shift) & 0x3FF;
            acc &= (shift == 0 ? 0 : ((1 << shift) - 1));
            accBits = shift;
            lv[li++] = v / 144;
            if (li < lv.length) lv[li++] = (v / 12) % 12;
            if (li < lv.length) lv[li++] = v % 12;
        }
        return lv;
    }

    public static class Parsed {
        public int seq, total; public byte[] chunk;
        /** 0 = data frame, 1 = HELLO, 2 = READY, 3 = DONE, 4 = ACK (missing-frame list). */
        public int control = 0;
    }

    public static Parsed parseLevels(int[] cells) {
        if (cells == null || cells.length < 30) return null;
        byte[] flat = new byte[BYTES_PER_FRAME];
        int fi = 0, acc = 0, accBits = 0;
        for (int i = 0; i + 2 < cells.length + 1 && i < cells.length; i += 3) {
            int r = cells[i];
            int g = i + 1 < cells.length ? cells[i + 1] : 0;
            int b = i + 2 < cells.length ? cells[i + 2] : 0;
            if (r > 11 || g > 11 || b > 11) return null;
            int v = r * 144 + g * 12 + b;
            if (v > 1023) return null;
            acc = (acc << 10) | v; accBits += 10;
            while (accBits >= 8 && fi < flat.length) {
                accBits -= 8;
                flat[fi++] = (byte) ((acc >> accBits) & 0xFF);
            }
            acc &= (accBits == 0 ? 0 : ((1 << accBits) - 1));
        }
        if ((flat[0] & 0xFF) != 0x43 || (flat[1] & 0xFF) != 0x42) return null;
        Parsed p = new Parsed();
        p.seq = ((flat[2] & 0xFF) << 8) | (flat[3] & 0xFF);
        p.total = ((flat[4] & 0xFF) << 8) | (flat[5] & 0xFF);
        int len = ((flat[6] & 0xFF) << 8) | (flat[7] & 0xFF);
        if (len < 0 || len > PAYLOAD_MAX || p.total <= 0) return null;
        // Control frame: seq and total both 0xFFFF, payload byte 0 is the type.
        boolean isControl = (p.seq == 0xFFFF && p.total == 0xFFFF && len >= 1);
        int crcOff = 8 + len;
        int want = ((flat[crcOff] & 0xFF) << 24) | ((flat[crcOff + 1] & 0xFF) << 16)
                 | ((flat[crcOff + 2] & 0xFF) << 8) | (flat[crcOff + 3] & 0xFF);
        if (crc32(flat, 0, crcOff) != want) return null;
        if (!isControl && p.seq >= p.total) return null;
        p.chunk = new byte[len];
        System.arraycopy(flat, 8, p.chunk, 0, len);
        if (isControl) p.control = p.chunk[0] & 0xFF;
        return p;
    }

    /** Control frame levels: 1=HELLO, 2=READY, 3=DONE, 4=ACK. */
    public static int[] controlLevels(int type) {
        return frameLevels(0xFFFF, 0xFFFF, new byte[]{(byte) type}, 0, 1);
    }

    public static int[] controlLevels(byte[] payload) {
        return frameLevels(0xFFFF, 0xFFFF, payload, 0, payload.length);
    }

    public static Bitmap render(int[] levels) {
        int px = 1152;
        Bitmap bmp = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888);
        Canvas cv = new Canvas(bmp);
        cv.drawColor(Color.BLACK);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        float cell = px / (float) COLS;
        float gap = cell * 0.10f;
        int li = 0;
        int[][] cornerCols = {{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {255, 255, 0}};
        for (int r = 0; r < ROWS; r++) {
            for (int c = 0; c < COLS; c++) {
                float x = c * cell + gap;
                float y = (ROWS - 1 - r) * cell + gap;
                float s = cell - gap * 2;
                if (isFinder(c, r)) {
                    int[] cc = cornerCols[finderCorner(c, r)];
                    p.setColor(Color.rgb(cc[0], cc[1], cc[2]));
                    cv.drawCircle(x + s / 2, y + s / 2, s / 2, p);
                    p.setColor(Color.WHITE);
                    cv.drawCircle(x + s / 2, y + s / 2, s * 0.17f, p);
                } else {
                    int rv = li < levels.length ? levels[li++] : 0;
                    int gv = li < levels.length ? levels[li++] : 0;
                    int bv = li < levels.length ? levels[li++] : 0;
                    p.setColor(Color.rgb(rv * 23, gv * 23, bv * 23));
                    cv.drawCircle(x + s / 2, y + s / 2, s / 2, p);
                }
            }
        }
        return bmp;
    }

    static int quant(int v) {
        int q = (v + 11) / 23;
        return q < 0 ? 0 : (q > 11 ? 11 : q);
    }

    /** Decode from an NV21 preview frame. Tries two sampling offsets. */
    public static Parsed decodeNV21(byte[] data, int w, int h) {
        int step = 4;
        float bestR = -1e9f, bestG = -1e9f, bestB = -1e9f, bestY = -1e9f;
        int rX = 0, rY = 0, gX = 0, gY = 0, bX = 0, bY = 0, yX = 0, yY = 0;
        for (int y = 0; y < h; y += step) {
            for (int x = 0; x < w; x += step) {
                int[] rgb = yuvToRgb(data, w, h, x, y);
                int R = rgb[0], G = rgb[1], B = rgb[2];
                float sR = R - G - B; if (sR > bestR) { bestR = sR; rX = x; rY = y; }
                float sG = G - R - B; if (sG > bestG) { bestG = sG; gX = x; gY = y; }
                float sB = B - R - G; if (sB > bestB) { bestB = sB; bX = x; bY = y; }
                float sY = R + G - 2 * B; if (sY > bestY) { bestY = sY; yX = x; yY = y; }
            }
        }
        if (bestR < 30 || bestG < 30 || bestB < 30 || bestY < 30) return null;
        // Logical row 0 is shown at the bottom. tl/tr/bl/br are logical corners:
        // red = bottom-left, green = bottom-right, blue = top-left, yellow = top-right.
        float[] tl = {rX, rY}, tr = {gX, gY}, bl = {bX, bY}, br = {yX, yY};
        float minD = Math.min(Math.min(dist(tl, tr), dist(tl, bl)), Math.min(dist(tr, br), dist(bl, br)));
        if (minD < 60) return null;
        float cell = minD / (COLS - 1);
        Parsed p = sample(data, w, h, tl, tr, bl, br);
        if (p != null) return p;
        float[] tl2 = {tl[0] - cell, tl[1] + cell}, tr2 = {tr[0] + cell, tr[1] + cell};
        float[] bl2 = {bl[0] - cell, bl[1] - cell}, br2 = {br[0] + cell, br[1] - cell};
        return sample(data, w, h, tl2, tr2, bl2, br2);
    }

    private static Parsed sample(byte[] data, int w, int h, float[] tl, float[] tr, float[] bl, float[] br) {
        int[] levels = new int[DATA_CELLS * 3];
        int li = 0;
        for (int row = 0; row < ROWS; row++) {
            for (int col = 0; col < COLS; col++) {
                if (isFinder(col, row)) continue;
                float u = (col - 1) / (float) (COLS - 3);
                float v = (row - 1) / (float) (ROWS - 3);
                float px = (1 - u) * (1 - v) * tl[0] + u * (1 - v) * tr[0] + (1 - u) * v * bl[0] + u * v * br[0];
                float py = (1 - u) * (1 - v) * tl[1] + u * (1 - v) * tr[1] + (1 - u) * v * bl[1] + u * v * br[1];
                int cx = Math.round(px), cy = Math.round(py);
                if (cx < 0) cx = 0; if (cx >= w) cx = w - 1;
                if (cy < 0) cy = 0; if (cy >= h) cy = h - 1;
                int[] rgb = yuvToRgb(data, w, h, cx, cy);
                if (li < levels.length) levels[li++] = quant(rgb[0]);
                if (li < levels.length) levels[li++] = quant(rgb[1]);
                if (li < levels.length) levels[li++] = quant(rgb[2]);
            }
        }
        return parseLevels(levels);
    }

    private static float dist(float[] a, float[] b) {
        float dx = a[0] - b[0], dy = a[1] - b[1];
        return (float) Math.sqrt(dx * dx + dy * dy);
    }

    static int[] yuvToRgb(byte[] data, int w, int h, int x, int y) {
        int Y = data[y * w + x] & 0xFF;
        int uvOff = w * h + (y / 2) * w + (x / 2) * 2;
        if (uvOff + 1 >= data.length) return new int[]{Y, Y, Y};
        int V = data[uvOff] & 0xFF;
        int U = data[uvOff + 1] & 0xFF;
        float yy = Y, uu = U - 128f, vv = V - 128f;
        int R = clamp(Math.round(yy + 1.402f * vv));
        int G = clamp(Math.round(yy - 0.344f * uu - 0.714f * vv));
        int B = clamp(Math.round(yy + 1.772f * uu));
        return new int[]{R, G, B};
    }
    private static int clamp(int v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }
}
