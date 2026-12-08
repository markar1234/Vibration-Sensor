#include "ADXL380.h"

// Μέγιστο μήκος μίας ανάγνωσης I2C. Το buffer του Wire στο arduino-esp32
// είναι 128 bytes· κρατάμε περιθώριο. 120 bytes = 60 τιμές, πολλαπλάσιο
// του 1, 2 και 3, ώστε ένα κομμάτι να μη «σπάει» ποτέ ένα σετ X/Y/Z.
static const uint8_t MAX_CHUNK_BYTES = 120;

ADXL380::ADXL380(uint8_t sdaPin, uint8_t sclPin, uint8_t i2cAddress)
  : _sda(sdaPin), _scl(sclPin), _addr(i2cAddress), _preferredAddr(i2cAddress),
    _busHz(400000), _sensitivityLsbPerG(7500.0f), _axesMask(AXIS_X | AXIS_Y | AXIS_Z),
    _axisCount(3), _errors(0), _failStep("none"), _lastDevId(0), _lastWireErr(0) {
}

// ---------------------------------------------------------------------------
// Χαμηλό επίπεδο I2C (κάθε αποτυχία μετριέται, ποτέ παλιά δεδομένα)
// ---------------------------------------------------------------------------
bool ADXL380::readRegs(uint8_t startReg, uint8_t *buf, uint8_t len) {
  memset(buf, 0, len);

  Wire.beginTransmission(_addr);
  Wire.write(startReg);
  uint8_t err = Wire.endTransmission(false);   // repeated start
  if (err != 0) {
    _lastWireErr = err;
    _errors++;
    return false;
  }

  uint8_t got = Wire.requestFrom(_addr, len);
  if (got != len) {
    while (Wire.available()) {
      Wire.read();
    }
    _lastWireErr = 255;
    _errors++;
    return false;
  }

  for (uint8_t i = 0; i < len; i++) {
    buf[i] = Wire.read();
  }
  return true;
}

bool ADXL380::writeReg(uint8_t reg, uint8_t value) {
  Wire.beginTransmission(_addr);
  Wire.write(reg);
  Wire.write(value);
  uint8_t err = Wire.endTransmission();
  if (err != 0) {
    _lastWireErr = err;
    _errors++;
    return false;
  }
  return true;
}

bool ADXL380::readRegister(uint8_t reg, uint8_t &value) {
  return readRegs(reg, &value, 1);
}

bool ADXL380::readAxis(uint8_t regH, int16_t &raw) {
  uint8_t b[2];
  if (!readRegs(regH, b, 2)) {
    return false;
  }
  raw = (int16_t)((b[0] << 8) | b[1]);
  return true;
}

// ---------------------------------------------------------------------------
// Αρχικοποίηση
// ---------------------------------------------------------------------------
void ADXL380::startBus() {
  Wire.begin(_sda, _scl);
  Wire.setClock(_busHz);
}

void ADXL380::setBusClock(uint32_t hz) {
  _busHz = hz;
  Wire.setClock(_busHz);
}

bool ADXL380::detectAddress() {
  // Πρώτα η προτιμώμενη διεύθυνση, μετά όλες όσες επιτρέπει το datasheet
  // (Table 20: 0x1D, 0x53, 0x54, 0x55).
  const uint8_t candidates[5] = {_preferredAddr, 0x1D, 0x53, 0x54, 0x55};
  for (uint8_t i = 0; i < 5; i++) {
    _addr = candidates[i];
    uint8_t id = 0;
    if (readRegister(ADXL380_REG_DEVID_AD, id) && id == ADXL380_DEVID_AD_VAL) {
      _lastDevId = id;
      return true;
    }
  }
  _addr = _preferredAddr;
  _failStep = "no ADXL380 at 0x1D/0x53/0x54/0x55";
  return false;
}

bool ADXL380::resetAndCheckId() {
  // Soft reset. Μπορεί να μην πάρει ACK επειδή ο αισθητήρας κάνει reset αμέσως.
  writeReg(ADXL380_REG_RESET, ADXL380_RESET_CODE);
  delay(20);   // ο επίσημος driver περιμένει 0.5 ms· εμείς πολύ περισσότερο
  _errors = 0;
  _lastWireErr = 0;
  _failStep = "none";

  uint8_t id = 0;
  if (readRegister(ADXL380_REG_DEVID_AD, id) && id == ADXL380_DEVID_AD_VAL) {
    _lastDevId = id;
    return true;
  }
  if (detectAddress()) {   // μετά το reset μπορεί να απαντά αλλού
    return true;
  }
  _lastDevId = id;
  _failStep = "DEVID read after reset";
  return false;
}

bool ADXL380::configureStream(uint8_t axesMask, uint8_t range, uint8_t lpfMode) {
  axesMask &= (AXIS_X | AXIS_Y | AXIS_Z);
  if (axesMask == 0) axesMask = AXIS_X | AXIS_Y | AXIS_Z;
  if (range > ADXL380_RANGE_16G) range = ADXL380_RANGE_4G;
  if (lpfMode > 3) lpfMode = 0;

  // 1) Standby: όλες οι αλλαγές ρυθμίσεων γίνονται εκτός μέτρησης.
  if (!writeReg(ADXL380_REG_OP_MODE, (uint8_t)(range << 6) | ADXL380_MODE_STANDBY)) {
    _failStep = "OP_MODE standby"; return false;
  }
  delay(2);

  // 2) Κανάλια + FIFO. Η απενεργοποίηση/επανενεργοποίηση του FIFO το αδειάζει.
  if (!writeReg(ADXL380_REG_DIG_EN, (uint8_t)(axesMask << 4))) {
    _failStep = "DIG_EN write"; return false;
  }

  // 3) FIFO σε λειτουργία stream (bits[5:4] = 2). Το watermark δεν το
  //    χρησιμοποιούμε (διαβάζουμε με polling), το βάζουμε στο μισό.
  uint8_t n = 0;
  for (uint8_t m = axesMask; m; m >>= 1) n += (m & 1);
  uint16_t wm = (ADXL380_FIFO_CAPACITY / 2 / n) * n;
  if (!writeReg(ADXL380_REG_FIFO_CONFIG0, (uint8_t)((2 << 4) | ((wm >> 8) & 0x01)))) {
    _failStep = "FIFO_CONFIG0 write"; return false;
  }
  if (!writeReg(ADXL380_REG_FIFO_CONFIG1, (uint8_t)(wm & 0xFF))) {
    _failStep = "FIFO_CONFIG1 write"; return false;
  }

  // 4) Φίλτρο: LPF στα bits[5:4]. Με ενεργό LPF ο driver παρακάμπτει το EQ
  //    (bit 6 = 1). HPF απενεργοποιημένο.
  uint8_t filt = (uint8_t)((lpfMode & 0x03) << 4);
  if (lpfMode != 0) filt |= (1 << 6);
  if (!writeReg(ADXL380_REG_FILTER, filt)) {
    _failStep = "FILTER write"; return false;
  }

  // 5) Ενεργοποίηση FIFO μαζί με τα κανάλια.
  if (!writeReg(ADXL380_REG_DIG_EN, (uint8_t)((axesMask << 4) | (1 << 3)))) {
    _failStep = "DIG_EN + FIFO write"; return false;
  }

  // 6) Είσοδος σε μέτρηση (HP, 8 kHz).
  if (!writeReg(ADXL380_REG_OP_MODE, (uint8_t)(range << 6) | ADXL380_MODE_HP)) {
    _failStep = "OP_MODE measure"; return false;
  }

  switch (range) {
    case ADXL380_RANGE_8G:  _sensitivityLsbPerG = 3750.0f; break;
    case ADXL380_RANGE_16G: _sensitivityLsbPerG = 1875.0f; break;
    default:                _sensitivityLsbPerG = 7500.0f; break;
  }
  _axesMask = axesMask;
  _axisCount = n;
  delay(5);
  return true;
}

int ADXL380::fifoEntries() {
  uint8_t b[2];
  if (!readRegs(ADXL380_REG_FIFO_STATUS0, b, 2)) {
    return -1;
  }
  return (int)(b[0] | ((b[1] & 0x01) << 8));
}

bool ADXL380::readFifo(int16_t* out, uint16_t nEntries) {
  // Διάβασμα σε κομμάτια των έως 60 τιμών, πάντα πολλαπλάσιο του πλήθους
  // αξόνων. Κάθε κομμάτι: γράφουμε τη διεύθυνση FIFO_DATA και διαβάζουμε·
  // ο αισθητήρας δίνει διαδοχικές τιμές του FIFO (χωρίς αύξηση διεύθυνσης).
  uint8_t buf[MAX_CHUNK_BYTES];
  uint16_t maxEntriesPerChunk = (MAX_CHUNK_BYTES / 2 / _axisCount) * _axisCount;
  uint16_t done = 0;
  while (done < nEntries) {
    uint16_t chunk = nEntries - done;
    if (chunk > maxEntriesPerChunk) chunk = maxEntriesPerChunk;
    if (!readRegs(ADXL380_REG_FIFO_DATA, buf, (uint8_t)(chunk * 2))) {
      return false;
    }
    for (uint16_t i = 0; i < chunk; i++) {
      out[done + i] = (int16_t)((buf[2 * i] << 8) | buf[2 * i + 1]);   // big-endian
    }
    done += chunk;
  }
  return true;
}

bool ADXL380::readSample(AdxlSample &out) {
  if (!readAxis(ADXL380_REG_XDATA_H, out.rawX)) return false;
  if (!readAxis(ADXL380_REG_YDATA_H, out.rawY)) return false;
  if (!readAxis(ADXL380_REG_ZDATA_H, out.rawZ)) return false;
  out.x = out.rawX / _sensitivityLsbPerG;
  out.y = out.rawY / _sensitivityLsbPerG;
  out.z = out.rawZ / _sensitivityLsbPerG;
  return true;
}
