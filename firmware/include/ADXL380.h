#pragma once
#include <Arduino.h>
#include <Wire.h>

/* =========================================================
 *  ADXL380.h – Οδηγός I2C για τον ADXL380 (έκδοση υψηλού ρυθμού)
 *
 *  Καταχωρητές και σειρά αρχικοποίησης από το επίσημο datasheet (Rev. A)
 *  και τον επίσημο driver της Analog Devices στον πυρήνα Linux
 *  (drivers/iio/accel/adxl380.c):
 *   - soft reset -> ενεργοποίηση καναλιών -> FIFO σε λειτουργία stream
 *     -> φίλτρο -> είσοδος σε μέτρηση (HP)
 *   - ODR 8 kHz (προεπιλογή μετά το reset στη λειτουργία HP)
 *   - FIFO 315 τιμών, κάθε τιμή int16 big-endian, με σειρά X, Y, Z για
 *     τα ενεργά κανάλια· διαβάζεται από τον καταχωρητή FIFO_DATA χωρίς
 *     αυτόματη αύξηση διεύθυνσης.
 * ========================================================= */

#define ADXL380_REG_DEVID_AD       0x00
#define ADXL380_REG_STATUS0        0x11
#define ADXL380_REG_XDATA_H        0x15
#define ADXL380_REG_YDATA_H        0x17
#define ADXL380_REG_ZDATA_H        0x19
#define ADXL380_REG_FIFO_DATA      0x1D
#define ADXL380_REG_FIFO_STATUS0   0x1E   // + 0x1F bit 0: πλήθος τιμών στο FIFO (9 bit)
#define ADXL380_REG_OP_MODE        0x26   // bits[7:6] εύρος, bits[3:0] λειτουργία
#define ADXL380_REG_DIG_EN         0x27   // bits[6:4] κανάλια Z/Y/X, bit 3 FIFO
#define ADXL380_REG_RESET          0x2A
#define ADXL380_REG_FIFO_CONFIG0   0x30   // bits[5:4] λειτουργία FIFO, bit 0 = bit 8 του watermark
#define ADXL380_REG_FIFO_CONFIG1   0x31   // bits[7:0] του watermark
#define ADXL380_REG_FILTER         0x50   // bit 6 EQ bypass, bits[5:4] LPF, bit 3 HPF path, bits[2:0] HPF

#define ADXL380_DEVID_AD_VAL       0xAD
#define ADXL380_RESET_CODE         0x52
#define ADXL380_FIFO_CAPACITY      315    // τιμές (όχι σετ X/Y/Z)
#define ADXL380_ODR_HZ             8000   // ODR της λειτουργίας HP μετά το reset

#define ADXL380_MODE_STANDBY       0x00
#define ADXL380_MODE_HP            0x0C

#define ADXL380_RANGE_4G           0x00   // 7500 LSB/g
#define ADXL380_RANGE_8G           0x01   // 3750 LSB/g
#define ADXL380_RANGE_16G          0x02   // 1875 LSB/g

// Μάσκες αξόνων (ίδια σειρά με τα bits του DIG_EN, μετατοπισμένα κατά 4)
#define AXIS_X 0x01
#define AXIS_Y 0x02
#define AXIS_Z 0x04

struct AdxlSample {
  int16_t rawX, rawY, rawZ;
  float x, y, z;
};

class ADXL380 {
  public:
    ADXL380(uint8_t sdaPin, uint8_t sclPin, uint8_t i2cAddress);

    // ---- Βασικά ----
    void startBus();
    void setBusClock(uint32_t hz);
    bool detectAddress();
    bool resetAndCheckId();
    bool readRegister(uint8_t reg, uint8_t &value);
    bool readSample(AdxlSample &out);          // από τους καταχωρητές δεδομένων

    // ---- Ροή υψηλού ρυθμού μέσω FIFO ----
    // axesMask: AXIS_X|AXIS_Y|AXIS_Z, range: ADXL380_RANGE_*,
    // lpfMode: 0 = χωρίς επιπλέον LPF, 1 = ODR/4, 2 = ODR/8, 3 = ODR/16
    // (στα 8 kHz: 2000, 1000, 500 Hz, κατά τον πίνακα adxl380_lpf_div του driver).
    bool configureStream(uint8_t axesMask, uint8_t range, uint8_t lpfMode);
    // Πλήθος τιμών που περιμένουν στο FIFO (-1 σε σφάλμα I2C).
    int  fifoEntries();
    // Διαβάζει nEntries τιμές (πολλαπλάσιο του πλήθους αξόνων) σε out[].
    bool readFifo(int16_t* out, uint16_t nEntries);

    float lsbPerG() const { return _sensitivityLsbPerG; }
    uint8_t axesMask() const { return _axesMask; }
    uint8_t axisCount() const { return _axisCount; }

    // ---- Διαγνωστικά ----
    uint32_t    errorCount() const { return _errors; }
    uint8_t     address() const { return _addr; }
    const char* initFailStep() const { return _failStep; }
    uint8_t     lastDevId() const { return _lastDevId; }
    uint8_t     lastWireError() const { return _lastWireErr; }

  private:
    uint8_t     _sda, _scl, _addr, _preferredAddr;
    uint32_t    _busHz;
    float       _sensitivityLsbPerG;
    uint8_t     _axesMask, _axisCount;
    uint32_t    _errors;
    const char* _failStep;
    uint8_t     _lastDevId;
    uint8_t     _lastWireErr;

    bool readRegs(uint8_t startReg, uint8_t *buf, uint8_t len);
    bool writeReg(uint8_t reg, uint8_t value);
    bool readAxis(uint8_t regH, int16_t &raw);
};
