#pragma once
#include <stdint.h>
#include <string.h>
#include <math.h>

/* =========================================================
 *  stream.h – Επεξεργασία της ροής υψηλού ρυθμού
 *
 *  Καθαρή λογική, χωρίς εξαρτήσεις από hardware, ώστε να ελέγχεται και
 *  σε προσομοίωση στον υπολογιστή.
 *
 *  ΜΟΡΦΗ ΠΑΚΕΤΟΥ ΡΟΗΣ (χαρακτηριστικό STREAM, ένα notification):
 *    byte 0-3 : δείκτης του 1ου δείγματος του πακέτου (uint32, little-endian)
 *    byte 4   : πλήθος σετ στο πακέτο (uint8)
 *    byte 5   : flags
 *                 bits 0-2 : ενεργοί άξονες (X=1, Y=2, Z=4)
 *                 bits 3-4 : εύρος (0 = ±4 g, 1 = ±8 g, 2 = ±16 g)
 *                 bit  5   : ασυνέχεια πριν από αυτό το πακέτο (υπερχείλιση FIFO)
 *                 bit  6   : δεδομένα benchmark (μετρητής, όχι μετρήσεις)
 *    byte 6.. : σετ δειγμάτων, για κάθε σετ οι ενεργοί άξονες με σειρά
 *               X, Y, Z, ο καθένας int16 little-endian σε LSB.
 *  Ο δέκτης ανιχνεύει χαμένα πακέτα όταν ο δείκτης του επόμενου πακέτου
 *  δεν ισούται με (δείκτης + πλήθος σετ) του προηγούμενου.
 * ========================================================= */

#define STREAM_HEADER_BYTES   6
#define STREAM_MAX_PAYLOAD    244          // BLE: MTU 247 - 3 (επικεφαλίδα ATT)
#define STREAM_WIFI_PAYLOAD   1536         // Wi-Fi: έως 255 σετ x 3 άξονες

#define STREAM_FLAG_DISCONT   0x20
#define STREAM_FLAG_BENCH     0x40

struct StreamPacket {            // ένα notification BLE
  uint16_t len;
  uint8_t  data[STREAM_MAX_PAYLOAD];
};

struct WifiPacket {              // ένα πακέτο ροής μέσα σε frame TCP
  uint16_t len;
  uint8_t  data[STREAM_WIFI_PAYLOAD];
};

// Πόσα σετ χωράνε σε ένα notification για δεδομένο MTU και πλήθος αξόνων.
inline uint8_t setsPerPacketFor(uint16_t mtu, uint8_t nAxes) {
  if (nAxes == 0) nAxes = 1;
  int payload = (int)mtu - 3;
  if (payload > STREAM_MAX_PAYLOAD) payload = STREAM_MAX_PAYLOAD;
  int sets = (payload - STREAM_HEADER_BYTES) / (2 * nAxes);
  if (sets < 1) sets = 1;
  if (sets > 255) sets = 255;
  return (uint8_t)sets;
}

// Σετ ανά πακέτο Wi-Fi: ~20 πακέτα/s (χαμηλή καθυστέρηση), έως 255.
inline uint8_t wifiSetsPerPacketFor(uint16_t rate, uint8_t nAxes) {
  if (nAxes == 0) nAxes = 1;
  int sets = rate / 20;
  if (sets < 8) sets = 8;
  int maxSets = (STREAM_WIFI_PAYLOAD - STREAM_HEADER_BYTES) / (2 * nAxes);
  if (sets > maxSets) sets = maxSets;
  if (sets > 255) sets = 255;
  return (uint8_t)sets;
}

// ---------------------------------------------------------------------------
// Αποδεκατισμός με μέσο όρο (boxcar): από τα 8 kHz του αισθητήρα στον
// ρυθμό εξόδου. Μαζί με το LPF του ADXL380 λειτουργεί ως φίλτρο
// αντι-αλλοίωσης (anti-aliasing).
// ---------------------------------------------------------------------------
class Decimator {
  public:
    void reset(uint8_t nAxes, uint16_t factor) {
      _n = nAxes > 3 ? 3 : nAxes;
      _factor = factor == 0 ? 1 : factor;
      _count = 0;
      memset(_acc, 0, sizeof(_acc));
    }
    // Προσθέτει ένα σετ. Επιστρέφει true όταν έτοιμο ένα σετ εξόδου στο out.
    bool push(const int16_t* in, int16_t* out) {
      for (uint8_t a = 0; a < _n; a++) _acc[a] += in[a];
      if (++_count < _factor) return false;
      for (uint8_t a = 0; a < _n; a++) {
        int32_t s = _acc[a];
        int32_t half = (int32_t)_factor / 2;
        int32_t v = (s >= 0) ? (s + half) / (int32_t)_factor : (s - half) / (int32_t)_factor;
        out[a] = (int16_t)v;
        _acc[a] = 0;
      }
      _count = 0;
      return true;
    }
  private:
    uint8_t  _n = 3;
    uint16_t _factor = 1;
    uint16_t _count = 0;
    int32_t  _acc[3] = {0, 0, 0};
};

// ---------------------------------------------------------------------------
// Συναρμολόγηση πακέτων BLE
// ---------------------------------------------------------------------------
class PacketBuilder {
  public:
    void reset(uint8_t nAxes, uint8_t axesMask, uint8_t rangeCode, uint8_t setsPerPacket) {
      _n = nAxes;
      _flagsBase = (uint8_t)((axesMask & 0x07) | ((rangeCode & 0x03) << 3));
      _setsPerPacket = setsPerPacket;
      _fill = 0;
      _discont = false;
      _bench = false;
    }
    void setSetsPerPacket(uint8_t n) { _setsPerPacket = n; _fill = 0; }
    void setBench(bool b) { _bench = b; }
    void markDiscontinuity() { _discont = true; }
    void dropPartial() { _fill = 0; }

    // Προσθέτει ένα σετ (με δείκτη δείγματος). Επιστρέφει true όταν το
    // πακέτο γέμισε και αντιγράφηκε στο out (outLen = μήκος σε bytes).
    bool add(const int16_t* set, uint32_t sampleIndex, uint8_t* out, uint16_t& outLen) {
      if (_fill == 0) _firstIndex = sampleIndex;
      uint8_t* p = &_buf[STREAM_HEADER_BYTES + (uint16_t)_fill * 2 * _n];
      for (uint8_t a = 0; a < _n; a++) {
        uint16_t v = (uint16_t)set[a];
        p[2 * a]     = (uint8_t)(v & 0xFF);        // little-endian
        p[2 * a + 1] = (uint8_t)(v >> 8);
      }
      _fill++;
      if (_fill < _setsPerPacket) return false;

      _buf[0] = (uint8_t)(_firstIndex & 0xFF);
      _buf[1] = (uint8_t)((_firstIndex >> 8) & 0xFF);
      _buf[2] = (uint8_t)((_firstIndex >> 16) & 0xFF);
      _buf[3] = (uint8_t)((_firstIndex >> 24) & 0xFF);
      _buf[4] = _fill;
      _buf[5] = (uint8_t)(_flagsBase | (_discont ? STREAM_FLAG_DISCONT : 0) |
                          (_bench ? STREAM_FLAG_BENCH : 0));
      outLen = (uint16_t)(STREAM_HEADER_BYTES + (uint16_t)_fill * 2 * _n);
      memcpy(out, _buf, outLen);
      _fill = 0;
      _discont = false;
      return true;
    }
  private:
    uint8_t  _n = 3, _flagsBase = 0, _setsPerPacket = 1, _fill = 0;
    bool     _discont = false, _bench = false;
    uint32_t _firstIndex = 0;
    uint8_t  _buf[STREAM_WIFI_PAYLOAD];
};

// ---------------------------------------------------------------------------
// Στατιστικά κραδασμού ανά άξονα σε παράθυρο: μέση τιμή (DC, π.χ.
// βαρύτητα), RMS της εναλλασσόμενης συνιστώσας (= επίπεδο κραδασμού) και
// μέγιστη απόκλιση από τη μέση τιμή. Σε LSB.
// ---------------------------------------------------------------------------
class VibStats {
  public:
    void reset() {
      _count = 0;
      for (int a = 0; a < 3; a++) { _sum[a] = 0; _sumSq[a] = 0; _min[a] = 32767; _max[a] = -32768; }
    }
    void add(const int16_t* full3) {   // πάντα 3 τιμές (0 για ανενεργό άξονα)
      for (int a = 0; a < 3; a++) {
        double v = full3[a];
        _sum[a] += v;
        _sumSq[a] += v * v;
        if (full3[a] < _min[a]) _min[a] = full3[a];
        if (full3[a] > _max[a]) _max[a] = full3[a];
      }
      _count++;
    }
    uint32_t count() const { return _count; }
    void result(float* mean, float* rmsAc, float* peak) const {
      for (int a = 0; a < 3; a++) {
        if (_count == 0) { mean[a] = rmsAc[a] = peak[a] = 0; continue; }
        double m = _sum[a] / _count;
        double var = _sumSq[a] / _count - m * m;
        mean[a] = (float)m;
        rmsAc[a] = (float)(var > 0 ? sqrt(var) : 0.0);
        double up = _max[a] - m, dn = m - _min[a];
        peak[a] = (float)(up > dn ? up : dn);
      }
    }
  private:
    uint32_t _count = 0;
    double   _sum[3] = {0, 0, 0}, _sumSq[3] = {0, 0, 0};
    int16_t  _min[3] = {32767, 32767, 32767}, _max[3] = {-32768, -32768, -32768};
};
