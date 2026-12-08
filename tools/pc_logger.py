#!/usr/bin/env python3
"""
pc_logger.py - Καταγραφή της ροής του VibrationSensor μέσω Wi-Fi (TCP) στον υπολογιστή.

Χρήση (ο υπολογιστής συνδεδεμένος στο Wi-Fi "VibrationSensor", κωδικός vibration123):
    python pc_logger.py                          # 10 s, αποθήκευση σε vib_<ώρα>.csv
    python pc_logger.py --seconds 30 --cmd "rate 8000" --cmd "range 8"
    python pc_logger.py --host 192.168.1.50      # αν η πλακέτα είναι σε λειτουργία Station
    python pc_logger.py --replay dump.bin        # αποκωδικοποίηση αρχείου με bytes TCP

Χρειάζεται μόνο Python 3. Αν υπάρχει numpy, στο τέλος τυπώνει και ανάλυση
(RMS ανά άξονα, κυρίαρχη συχνότητα, ταχύτητα δόνησης RMS 10-1000 Hz κατά ISO).

Πρωτόκολλο (ίδιο με το firmware, βλ. config.h / stream.h):
  frame TCP : [τύπος u8][μήκος u16 LE][δεδομένα]
              τύπος 1 = πακέτο ροής, 2 = κατάσταση (κείμενο), 3 = εντολή (προς την πλακέτα)
  πακέτο    : [δείκτης 1ου δείγματος u32 LE][πλήθος σετ u8][flags u8][σετ: int16 LE ανά άξονα]
  flags     : bits 0-2 άξονες (X=1,Y=2,Z=4), bits 3-4 εύρος (0=4g,1=8g,2=16g),
              bit 5 ασυνέχεια (υπερχείλιση FIFO), bit 6 δεδομένα benchmark
"""
import argparse
import socket
import struct
import sys
import time

LSB_PER_G = {0: 7500.0, 1: 3750.0, 2: 1875.0}


class FrameParser:
    def __init__(self):
        self.buf = bytearray()

    def feed(self, data):
        self.buf.extend(data)
        frames = []
        while len(self.buf) >= 3:
            ftype = self.buf[0]
            flen = self.buf[1] | (self.buf[2] << 8)
            if len(self.buf) < 3 + flen:
                break
            frames.append((ftype, bytes(self.buf[3:3 + flen])))
            del self.buf[:3 + flen]
        return frames


def decode_packet(p):
    """Επιστρέφει (δείκτης, flags, [(x, y, z), ...]) με τιμές σε g (None για ανενεργό άξονα)."""
    if len(p) < 6:
        return None
    first, nsets, flags = struct.unpack_from("<IBB", p, 0)
    mask = flags & 0x07
    rng = (flags >> 3) & 0x03
    axes = [a for a in range(3) if mask & (1 << a)]
    if not axes or len(p) < 6 + nsets * 2 * len(axes):
        return None
    lsb = LSB_PER_G.get(rng, 7500.0)
    vals = struct.unpack_from("<%dh" % (nsets * len(axes)), p, 6)
    sets = []
    k = 0
    for _ in range(nsets):
        s = [None, None, None]
        for a in axes:
            s[a] = vals[k] / lsb
            k += 1
        sets.append(tuple(s))
    return first, flags, sets


class Recorder:
    def __init__(self, csv_path):
        self.csv = open(csv_path, "w", encoding="ascii") if csv_path else None
        if self.csv:
            self.csv.write("index,x_g,y_g,z_g\n")
        self.next_index = None
        self.sets = 0
        self.lost = 0
        self.discont = 0
        self.status = {}
        self.x, self.y, self.z = [], [], []
        self.sec_sets = 0
        self.sec_bytes = 0

    def on_frame(self, ftype, payload):
        self.sec_bytes += len(payload) + 3
        if ftype == 2:
            text = payload.decode("ascii", "replace")
            self.status = dict(kv.split("=", 1) for kv in text.split() if "=" in kv)
        elif ftype == 1:
            d = decode_packet(payload)
            if d is None:
                return
            first, flags, sets = d
            if self.next_index is not None and first != self.next_index:
                self.lost += (first - self.next_index) & 0xFFFFFFFF
            if flags & 0x20:
                self.discont += 1
            self.next_index = (first + len(sets)) & 0xFFFFFFFF
            for i, (x, y, z) in enumerate(sets):
                if self.csv:
                    f = lambda v: "" if v is None else "%.6f" % v
                    self.csv.write("%d,%s,%s,%s\n" % (first + i, f(x), f(y), f(z)))
                self.x.append(x or 0.0)
                self.y.append(y or 0.0)
                self.z.append(z or 0.0)
            self.sets += len(sets)
            self.sec_sets += len(sets)

    def close(self):
        if self.csv:
            self.csv.close()


def analyse(rec, rate):
    """Ίδιος αλγόριθμος με την εφαρμογή: RMS (χωρίς DC), κυρίαρχη συχνότητα, v_rms 10-1000 Hz."""
    try:
        import numpy as np
    except ImportError:
        print("(για ανάλυση: pip install numpy)")
        return
    if rec.sets < 256 or rate <= 0:
        return
    g = 9.80665
    n = 1 << int(np.floor(np.log2(min(rec.sets, rate * 2))))   # έως ~2 s
    data = np.array([rec.x[-n:], rec.y[-n:], rec.z[-n:]]) * g     # m/s^2
    data -= data.mean(axis=1, keepdims=True)
    rms_g = np.sqrt((data ** 2).mean(axis=1)) / g
    w = np.hanning(n)
    spec = np.abs(np.fft.rfft(data * w, axis=1)) ** 2
    p = 2.0 * spec / (n * (w ** 2).sum())                         # μέση τετραγωνική τιμή ανά bin
    f = np.fft.rfftfreq(n, 1.0 / rate)
    total = p.sum(axis=0)
    band = (f >= 2.0)
    fdom = f[band][np.argmax(total[band])] if band.any() else 0.0
    iso = (f >= 10.0) & (f <= min(1000.0, rate / 2.0))
    v_rms = np.sqrt((total[iso] / (2 * np.pi * f[iso]) ** 2).sum()) * 1000.0   # mm/s
    print("Ανάλυση των τελευταίων %d δειγμάτων (%.2f s):" % (n, n / rate))
    print("  RMS κραδασμού (χωρίς DC): X=%.2f mg  Y=%.2f mg  Z=%.2f mg" % tuple(rms_g * 1000))
    print("  Κυρίαρχη συχνότητα: %.1f Hz" % fdom)
    print("  Ταχύτητα δόνησης RMS (10-1000 Hz, ISO 10816): %.2f mm/s" % v_rms)


def main():
    ap = argparse.ArgumentParser(description="VibrationSensor Wi-Fi logger")
    ap.add_argument("--host", default="192.168.4.1")
    ap.add_argument("--port", type=int, default=3333)
    ap.add_argument("--seconds", type=float, default=10.0)
    ap.add_argument("--csv", default=None, help="αρχείο CSV (προεπιλογή: vib_<ώρα>.csv)")
    ap.add_argument("--cmd", action="append", default=[], help="εντολή πριν την καταγραφή, π.χ. \"rate 8000\"")
    ap.add_argument("--replay", default=None, help="αποκωδικοποίηση αρχείου με bytes TCP")
    args = ap.parse_args()

    csv_path = args.csv or time.strftime("vib_%Y%m%d_%H%M%S.csv")
    rec = Recorder(None if args.replay else csv_path)
    parser = FrameParser()

    if args.replay:
        data = open(args.replay, "rb").read()
        for ftype, payload in parser.feed(data):
            rec.on_frame(ftype, payload)
        print("Replay: %d σετ, χαμένα %d, ασυνέχειες %d, status rate=%s" %
              (rec.sets, rec.lost, rec.discont, rec.status.get("rate")))
        analyse(rec, float(rec.status.get("rate", 0) or 0))
        return

    print("Σύνδεση στο %s:%d ..." % (args.host, args.port))
    s = socket.create_connection((args.host, args.port), timeout=5)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    for c in args.cmd:
        b = c.encode("ascii")
        s.sendall(bytes([3, len(b) & 0xFF, len(b) >> 8]) + b)
        print("Εντολή: %s" % c)
    if args.cmd:   # λίγος χρόνος για να εφαρμοστούν οι ρυθμίσεις
        t_end = time.time() + 0.5
        while time.time() < t_end:
            s.settimeout(0.1)
            try:
                parser.feed(s.recv(65536))
            except socket.timeout:
                pass
        parser = FrameParser()

    s.settimeout(1.0)
    t0 = time.time()
    t_sec = t0
    try:
        while time.time() - t0 < args.seconds:
            try:
                data = s.recv(65536)
            except socket.timeout:
                continue
            if not data:
                print("Η πλακέτα έκλεισε τη σύνδεση.")
                break
            for ftype, payload in parser.feed(data):
                rec.on_frame(ftype, payload)
            now = time.time()
            if now - t_sec >= 1.0:
                print("%5.1f s | %6d σετ/s | %6.1f kB/s | χαμένα %d | ασυνέχειες %d | rate=%s axes=%s range=%sg" %
                      (now - t0, rec.sec_sets / (now - t_sec), rec.sec_bytes / (now - t_sec) / 1000.0,
                       rec.lost, rec.discont, rec.status.get("rate"), rec.status.get("axes"),
                       rec.status.get("range")))
                rec.sec_sets = 0
                rec.sec_bytes = 0
                t_sec = now
    except KeyboardInterrupt:
        pass
    finally:
        s.close()
        rec.close()

    dur = time.time() - t0
    print("Σύνολο: %d σετ σε %.1f s (%.0f σετ/s), χαμένα %d, ασυνέχειες %d -> %s" %
          (rec.sets, dur, rec.sets / dur if dur else 0, rec.lost, rec.discont, csv_path))
    analyse(rec, float(rec.status.get("rate", 0) or 0))


if __name__ == "__main__":
    main()
