/* =========================================================
 *  main.cpp   (έκδοση υψηλού ρυθμού, PlatformIO / VS Code)
 *
 *  ESP32-S3-MINI-1-N8  +  ADXL380 (I2C, FIFO)  +  BLE (NimBLE-Arduino 2.x)
 *  + Wi-Fi (TCP, θύρα WIFI_TCP_PORT)
 *
 *  Ροή δεδομένων:
 *    ADXL380 (8 kHz, FIFO) --I2C--> task δειγματοληψίας (core 1):
 *      αποδεκατισμός -> στατιστικά κραδασμού -> πακέτα -> ουρά
 *    ουρά --> task αποστολής (core 0) --> BLE notify (χαρακτηριστικό STREAM)
 *    ουρά Wi-Fi --> task Wi-Fi (core 0) --> TCP client (frames, βλ. config.h)
 *
 *  Χαρακτηριστικά BLE (ίδιο service):
 *    DATA    (παλιό): 12 bytes, 3 x float32 σε g, 10 Hz -> η τωρινή εφαρμογή
 *    STREAM  (νέο)  : πακέτα υψηλού ρυθμού, μορφή στο stream.h
 *    STATUS  (νέο)  : κείμενο "κλειδί=τιμή" με ρυθμίσεις/στατιστικά, 1 Hz
 *    CONTROL (νέο)  : εντολές κειμένου (ίδιες με του Serial Monitor)
 *
 *  Εντολές (Serial Monitor ή CONTROL): γράψε "help".
 *  Όλα τα μηνύματα προς το Serial είναι σκόπιμα σε ASCII (βλ. config.h).
 * ========================================================= */

#include <Arduino.h>
#include <Wire.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>
#include <ctype.h>
#include <NimBLEDevice.h>
#include <WiFi.h>
#include "config.h"
#include "ADXL380.h"
#include "stream.h"

#ifndef BLE_GAP_LE_PHY_2M_MASK
#define BLE_GAP_LE_PHY_2M_MASK 0x02
#endif

// ===========================================================================
// Ρυθμίσεις ροής
// ===========================================================================
struct StreamConfig {
  uint16_t rate;       // δείγματα/s ανά άξονα στην έξοδο
  uint8_t  axes;       // μάσκα X=1, Y=2, Z=4
  uint8_t  range;      // 0 = ±4 g, 1 = ±8 g, 2 = ±16 g
  uint16_t lpfHz;      // 0, 2000, 1000, 500
  uint32_t i2cHz;      // ρολόι I2C
  bool     streaming;  // αποστολή πακέτων STREAM
  uint16_t benchRate;  // 0 = κανονική λειτουργία, αλλιώς συνθετικά σετ/s
  bool     legacy;     // αποστολή του παλιού χαρακτηριστικού στα 10 Hz
};

static StreamConfig gCfg = {STREAM_DEFAULT_RATE, STREAM_DEFAULT_AXES, STREAM_DEFAULT_RANGE,
                            STREAM_DEFAULT_LPF_HZ, STREAM_DEFAULT_I2C_HZ, true, 0, true};
static StreamConfig gReq = gCfg;             // ζητούμενες (από εντολές)
static volatile bool gReqPending = false;
static portMUX_TYPE gMux = portMUX_INITIALIZER_UNLOCKED;

// ===========================================================================
// Στατιστικά και κοινή κατάσταση
// ===========================================================================
struct Stats {
  volatile uint32_t setsIn, setsOut, pktsQueued, pktsSent, bytesSent;
  volatile uint32_t qDrops, txRetries, txFails, fifoOverflows, reinits;
  volatile uint32_t wifiPktsQueued, wifiPktsSent, wifiBytesSent, wifiQDrops;
};
static Stats gStats = {};

// Αύξηση μετρητή που διαβάζεται από άλλο task (απλή ανάθεση: χωρίς τα
// deprecated ++ / += σε volatile του C++20).
static inline void inc(volatile uint32_t& x, uint32_t d = 1) { x = x + d; }

static int16_t  gLatest[3] = {0, 0, 0};        // τελευταίο σετ εξόδου (LSB)
static float    gLsb = 7500.0f;
static float    gVibMean[3], gVibRms[3], gVibPeak[3];   // σε LSB, παράθυρο 1 s
static volatile uint32_t gVibSeq = 0;
static volatile uint32_t gSampleIndex = 0;

ADXL380 accel(PIN_I2C_SDA, PIN_I2C_SCL, ADXL380_I2C_ADDRESS);

NimBLEServer*         pServer = nullptr;
NimBLEAdvertising*    pAdvertising = nullptr;
NimBLECharacteristic* pLegacyChar = nullptr;
NimBLECharacteristic* pStreamChar = nullptr;
NimBLECharacteristic* pStatusChar = nullptr;
NimBLECharacteristic* pControlChar = nullptr;

static volatile bool     gConnected = false, gStreamSub = false, gStatusSub = false;
static volatile uint16_t gConnHandle = 0, gMtu = 23;
static volatile float    gConnItvlMs = 0;
static volatile uint8_t  gPhy = 1;
static volatile bool     gMtuChanged = false;

static QueueHandle_t gPktQueue = nullptr;
static QueueHandle_t gCmdQueue = nullptr;
static QueueHandle_t gWifiQueue = nullptr;
struct CmdLine { char text[128]; };

// ---- Wi-Fi ----
struct WifiRequest { uint8_t mode; char ssid[33]; char pass[65]; };
static WifiRequest   gWifiReq = {WIFI_DEFAULT_MODE, WIFI_STA_SSID, WIFI_STA_PASS};
static volatile bool gWifiReqPending = true;      // εφαρμογή της προεπιλογής στην εκκίνηση
static volatile uint8_t gWifiMode = 0;            // 0 off, 1 AP, 2 STA
static volatile bool gWifiUp = false;             // το δίκτυο είναι έτοιμο (AP ή STA συνδεδεμένο)
static volatile bool gWifiClient = false;         // υπάρχει συνδεδεμένος client TCP
static char          gWifiIp[16] = "0.0.0.0";
static char          gStatusBuf[360] = "starting";
static volatile uint32_t gStatusSeq = 0;
WiFiServer           gTcpServer(WIFI_TCP_PORT);

const char* volatile gStage = "boot";
volatile bool gRunning = false;

// ===========================================================================
// Βοηθητικά
// ===========================================================================
static uint8_t countAxes(uint8_t m) {
  return (uint8_t)(((m >> 0) & 1) + ((m >> 1) & 1) + ((m >> 2) & 1));
}

static const char* axesName(uint8_t m, char* buf) {
  int i = 0;
  if (m & AXIS_X) buf[i++] = 'X';
  if (m & AXIS_Y) buf[i++] = 'Y';
  if (m & AXIS_Z) buf[i++] = 'Z';
  buf[i] = 0;
  return buf;
}

static uint8_t lpfModeFromHz(uint16_t hz) {
  // Πίνακας adxl380_lpf_div του driver: γωνία = ODR / {1, 4, 8, 16}.
  switch (hz) {
    case 2000: return 1;
    case 1000: return 2;
    case 500:  return 3;
    default:   return 0;
  }
}

static bool validRate(int r) {
  return r == 8000 || r == 4000 || r == 2000 || r == 1000 || r == 500;
}

static uint8_t rangeG(uint8_t code) {
  return code == 1 ? 8 : (code == 2 ? 16 : 4);
}

static void expandToXYZ(const int16_t* in, uint8_t mask, int16_t* full) {
  uint8_t k = 0;
  for (uint8_t a = 0; a < 3; a++) {
    full[a] = (mask & (1 << a)) ? in[k++] : 0;
  }
}

// ===========================================================================
// Heartbeat: τυπώνει μόνο όταν δεν είμαστε σε κανονική λειτουργία.
// ===========================================================================
void heartbeatTask(void*) {
  for (;;) {
    if (!gRunning) {
      Serial.printf("[alive] %lu s | stage: %s\n", (unsigned long)(millis() / 1000), gStage);
    }
    vTaskDelay(pdMS_TO_TICKS(3000));
  }
}

// ===========================================================================
// BLE callbacks
// ===========================================================================
class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* s, NimBLEConnInfo& connInfo) override {
      gConnHandle = connInfo.getConnHandle();
      gConnected = true;
      gMtu = connInfo.getMTU();
      gConnItvlMs = connInfo.getConnInterval() * 1.25f;
      Serial.println("[BLE] Connected - requesting 2M PHY, 251-byte packets, 15-30 ms interval.");
      // 2M PHY και μεγάλα πακέτα: λιγότερος χρόνος εκπομπής ανά byte. Διάστημα
      // 15-30 ms: λιγότερες αφυπνίσεις του ραδιοπομπού (αρκεί για 2000 S/s x 3).
      s->updateConnParams(gConnHandle, BLE_CONN_ITVL_MIN, BLE_CONN_ITVL_MAX, 0, 400);   // timeout 4 s
      s->setDataLen(gConnHandle, 251);
      s->updatePhy(gConnHandle, BLE_GAP_LE_PHY_2M_MASK, BLE_GAP_LE_PHY_2M_MASK, 0);
    }

    void onDisconnect(NimBLEServer* s, NimBLEConnInfo& connInfo, int reason) override {
      gConnected = false;
      gStreamSub = false;
      gStatusSub = false;
      gMtu = 23;
      Serial.printf("[BLE] Disconnected (reason %d) - restarting advertising.\n", reason);
      pAdvertising->start();
    }

    void onMTUChange(uint16_t MTU, NimBLEConnInfo& connInfo) override {
      gMtu = MTU;
      gMtuChanged = true;
      Serial.printf("[BLE] MTU = %u\n", MTU);
    }

    void onConnParamsUpdate(NimBLEConnInfo& connInfo) override {
      gConnItvlMs = connInfo.getConnInterval() * 1.25f;
      Serial.printf("[BLE] Connection interval = %.2f ms\n", gConnItvlMs);
    }

    void onPhyUpdate(NimBLEConnInfo& connInfo, uint8_t txPhy, uint8_t rxPhy) override {
      gPhy = txPhy;
      Serial.printf("[BLE] PHY tx=%u rx=%u (1 = 1M, 2 = 2M)\n", txPhy, rxPhy);
    }
};

class CharCallbacks : public NimBLECharacteristicCallbacks {
    void onSubscribe(NimBLECharacteristic* c, NimBLEConnInfo& connInfo, uint16_t subValue) override {
      bool on = (subValue & 0x01) != 0;
      if (c == pStreamChar) {
        gStreamSub = on;
        Serial.printf("[BLE] Stream %s\n", on ? "subscribed" : "unsubscribed");
      } else if (c == pStatusChar) {
        gStatusSub = on;
      }
    }

    void onWrite(NimBLECharacteristic* c, NimBLEConnInfo& connInfo) override {
      if (c != pControlChar || gCmdQueue == nullptr) return;
      NimBLEAttValue v = c->getValue();
      CmdLine cmd;
      size_t n = v.size() < sizeof(cmd.text) - 1 ? v.size() : sizeof(cmd.text) - 1;
      memcpy(cmd.text, v.data(), n);
      cmd.text[n] = 0;
      xQueueSend(gCmdQueue, &cmd, 0);
    }
};

static CharCallbacks gCharCallbacks;

// ===========================================================================
// I2C διαγνωστικά
// ===========================================================================
void scanI2CBus() {
  Serial.printf("Scanning I2C bus (SDA=GPIO%d, SCL=GPIO%d)...\n", PIN_I2C_SDA, PIN_I2C_SCL);
  uint8_t found = 0;
  for (uint8_t addr = 0x08; addr <= 0x77; addr++) {
    Wire.beginTransmission(addr);
    if (Wire.endTransmission() != 0) continue;
    found++;
    uint8_t id = 0x00;
    Wire.beginTransmission(addr);
    Wire.write(ADXL380_REG_DEVID_AD);
    Wire.endTransmission(false);
    if (Wire.requestFrom(addr, (uint8_t)1) == 1) id = Wire.read();
    Serial.printf("  -> device at 0x%02X, reg 0x00 = 0x%02X%s\n", addr, id,
                  id == ADXL380_DEVID_AD_VAL ? "  <- ADXL380" : "");
  }
  if (found == 0) {
    Serial.println("  No device answered: check ADXL380 soldering/supply and R_SDA / R_SCL.");
  }
}

void recoverI2CBus() {
  Wire.end();
  pinMode(PIN_I2C_SCL, OUTPUT_OPEN_DRAIN);
  digitalWrite(PIN_I2C_SCL, HIGH);
  for (int i = 0; i < 9; i++) {
    digitalWrite(PIN_I2C_SCL, LOW);
    delayMicroseconds(10);
    digitalWrite(PIN_I2C_SCL, HIGH);
    delayMicroseconds(10);
  }
  pinMode(PIN_I2C_SDA, OUTPUT_OPEN_DRAIN);
  digitalWrite(PIN_I2C_SDA, LOW);
  delayMicroseconds(10);
  digitalWrite(PIN_I2C_SDA, HIGH);
  delayMicroseconds(10);
  pinMode(PIN_I2C_SDA, INPUT);
  pinMode(PIN_I2C_SCL, INPUT);
  accel.startBus();
  accel.setBusClock(gCfg.i2cHz);
}

// ===========================================================================
// Δειγματοληψία (task στο core 1)
// ===========================================================================
// Μετά από κάθε (επαν)ρύθμιση του αισθητήρα (standby -> μέτρηση) τα ψηφιακά
// φίλτρα του χρειάζονται λίγο χρόνο για να σταθεροποιηθούν· τα πρώτα δείγματα
// μπορεί να έχουν μεταβατικό «κτύπημα». Τα πετάμε: 50 ms = 400 σετ στα 8 kHz.
static const uint32_t SETTLE_SETS = (uint32_t)ADXL380_ODR_HZ * 50 / 1000;
static uint32_t gSettleSets = 0;

static Decimator     gDecim;
static PacketBuilder gBuilder;        // πακέτα BLE (έως 244 bytes)
static PacketBuilder gWifiBuilder;    // πακέτα Wi-Fi (έως 1536 bytes)
static VibStats      gVib;

static void setupPipeline() {
  uint8_t n = countAxes(gCfg.axes);
  gDecim.reset(n, (uint16_t)(ADXL380_ODR_HZ / gCfg.rate));
  gBuilder.reset(n, gCfg.axes, gCfg.range, setsPerPacketFor(gMtu, n));
  gBuilder.setBench(gCfg.benchRate > 0);
  gWifiBuilder.reset(n, gCfg.axes, gCfg.range,
                     wifiSetsPerPacketFor(gCfg.benchRate ? gCfg.benchRate : gCfg.rate, n));
  gWifiBuilder.setBench(gCfg.benchRate > 0);
  gVib.reset();
  gLsb = (gCfg.range == 1) ? 3750.0f : (gCfg.range == 2 ? 1875.0f : 7500.0f);
  // Νέες ρυθμίσεις: το πρώτο πακέτο σημαδεύεται ως ασυνέχεια, ώστε η
  // εφαρμογή να μην ανακατέψει παλιά και νέα δείγματα στην ίδια ανάλυση.
  gBuilder.markDiscontinuity();
  gWifiBuilder.markDiscontinuity();
}

static void emitSet(const int16_t* set, bool toBle, bool toWifi) {
  static StreamPacket pkt;
  static WifiPacket   wpkt;
  if (toBle && gBuilder.add(set, gSampleIndex, pkt.data, pkt.len)) {
    if (xQueueSend(gPktQueue, &pkt, 0) == pdTRUE) {
      inc(gStats.pktsQueued);
    } else {
      inc(gStats.qDrops);   // το BLE δεν προλαβαίνει
    }
  }
  if (toWifi && gWifiBuilder.add(set, gSampleIndex, wpkt.data, wpkt.len)) {
    if (xQueueSend(gWifiQueue, &wpkt, 0) == pdTRUE) {
      inc(gStats.wifiPktsQueued);
    } else {
      inc(gStats.wifiQDrops);   // το Wi-Fi δεν προλαβαίνει
    }
  }
}

static bool initSensorStream(uint32_t attempt) {
  gStage = "ADXL380 init";
  accel.startBus();
  accel.setBusClock(gCfg.i2cHz);
  if (!accel.detectAddress() || !accel.resetAndCheckId() ||
      !accel.configureStream(gCfg.axes, gCfg.range, lpfModeFromHz(gCfg.lpfHz))) {
    Serial.printf("ERROR: ADXL380 init failed at step '%s' | addr=0x%02X | DEVID=0x%02X | "
                  "Wire code=%u | I2C %lu kHz\n",
                  accel.initFailStep(), accel.address(), accel.lastDevId(),
                  accel.lastWireError(), (unsigned long)(gCfg.i2cHz / 1000));
    scanI2CBus();
    if (attempt % 2 == 0) {
      Serial.println("Trying I2C bus recovery...");
      recoverI2CBus();
    }
    return false;
  }
  if (accel.address() != ADXL380_I2C_ADDRESS) {
    Serial.printf("WARNING: ADXL380 answered at 0x%02X instead of 0x%02X "
                  "(check R_ASEL0 / R_ASEL1 soldering).\n",
                  accel.address(), ADXL380_I2C_ADDRESS);
  }
  Serial.printf("ADXL380 OK at 0x%02X: FIFO stream, ODR %d Hz, I2C %lu kHz.\n",
                accel.address(), ADXL380_ODR_HZ, (unsigned long)(gCfg.i2cHz / 1000));
  return true;
}

// Ένα βήμα του task δειγματοληψίας (καλείται κάθε ~1 ms).
static void acqStep() {
  static int16_t  fifo[ADXL380_FIFO_CAPACITY];
  static bool     sensorReady = false, pipelineReady = false;
  static uint32_t initAttempt = 0, lastInitMs = 0, consecutiveErr = 0;
  static uint32_t benchLastMs = 0;
  static float    benchAcc = 0;
  static uint16_t benchCounter = 0;

  // 1) Νέες ρυθμίσεις από εντολή
  if (gReqPending) {
    StreamConfig req;
    portENTER_CRITICAL(&gMux);
    req = gReq;
    gReqPending = false;
    portEXIT_CRITICAL(&gMux);
    bool sensorChange = req.axes != gCfg.axes || req.range != gCfg.range || req.lpfHz != gCfg.lpfHz;
    bool busChange = req.i2cHz != gCfg.i2cHz;
    gCfg = req;
    if (busChange) accel.setBusClock(gCfg.i2cHz);
    if (sensorReady && (sensorChange || busChange)) {
      if (!accel.configureStream(gCfg.axes, gCfg.range, lpfModeFromHz(gCfg.lpfHz))) {
        Serial.printf("ERROR: reconfiguration failed at step '%s'\n", accel.initFailStep());
        sensorReady = false;
      }
      gSettleSets = SETTLE_SETS;
    }
    pipelineReady = false;
    benchLastMs = millis();
    benchAcc = 0;
  }
  if (gMtuChanged) {
    gMtuChanged = false;
    pipelineReady = false;
  }

  // 2) Benchmark: συνθετικά δεδομένα, χωρίς αισθητήρα -> όριο του BLE
  if (gCfg.benchRate > 0) {
    if (!pipelineReady) {
      setupPipeline();
      pipelineReady = true;
      benchLastMs = millis();
      benchAcc = 0;
    }
    gStage = "benchmark";
    gRunning = true;
    uint32_t now = millis();
    benchAcc += (now - benchLastMs) * (gCfg.benchRate / 1000.0f);
    benchLastMs = now;
    uint32_t nGen = (uint32_t)benchAcc;
    benchAcc -= nGen;
    if (nGen > 2000) nGen = 2000;
    uint8_t n = countAxes(gCfg.axes);
    bool toBle = gConnected && gStreamSub;
    bool toWifi = gWifiClient;
    if (!toBle) gBuilder.dropPartial();
    if (!toWifi) gWifiBuilder.dropPartial();
    int16_t set[3];
    for (uint32_t i = 0; i < nGen; i++) {
      for (uint8_t a = 0; a < n; a++) set[a] = (int16_t)(benchCounter + a);
      benchCounter++;
      inc(gStats.setsOut);
      if (toBle || toWifi) emitSet(set, toBle, toWifi);
      gSampleIndex = gSampleIndex + 1;
    }
    return;
  }

  // 3) Αισθητήρας: (επαν)αρχικοποίηση όταν χρειάζεται
  if (!sensorReady) {
    gRunning = false;
    if (initAttempt == 0 || millis() - lastInitMs >= 3000) {
      lastInitMs = millis();
      initAttempt++;
      sensorReady = initSensorStream(initAttempt);
      if (sensorReady) {
        inc(gStats.reinits);
        consecutiveErr = 0;
        pipelineReady = false;
        gSettleSets = SETTLE_SETS;
      } else if (gCfg.i2cHz > 400000) {
        Serial.printf("WARNING: no response at %lu kHz - falling back to 400 kHz.\n",
                      (unsigned long)(gCfg.i2cHz / 1000));
        gCfg.i2cHz = 400000;
        portENTER_CRITICAL(&gMux);
        gReq.i2cHz = 400000;
        portEXIT_CRITICAL(&gMux);
      }
    }
    return;
  }
  if (!pipelineReady) {
    setupPipeline();
    pipelineReady = true;
  }
  gStage = "running";
  gRunning = true;

  // 4) Ανάγνωση FIFO
  int n = accel.fifoEntries();
  if (n < 0) {
    if (++consecutiveErr >= 50) {
      Serial.println("WARNING: ADXL380 not responding - reinitializing...");
      sensorReady = false;
    }
    return;
  }
  uint8_t setSize = accel.axisCount();
  int cap = (ADXL380_FIFO_CAPACITY / setSize) * setSize;
  if (n >= cap) {
    inc(gStats.fifoOverflows);          // το I2C δεν προλαβαίνει τον αισθητήρα
    gBuilder.markDiscontinuity();
    gWifiBuilder.markDiscontinuity();
  }
  n -= n % setSize;
  if (n == 0) return;

  if (!accel.readFifo(fifo, (uint16_t)n)) {
    gBuilder.markDiscontinuity();
    gWifiBuilder.markDiscontinuity();
    if (++consecutiveErr >= 50) {
      Serial.println("WARNING: ADXL380 not responding - reinitializing...");
      sensorReady = false;
    } else {
      // Επανασυγχρονισμός: η επαναρρύθμιση αδειάζει το FIFO, ώστε να μη
      // μείνει «μισό» σετ μετά από ανάγνωση που κόπηκε.
      accel.configureStream(gCfg.axes, gCfg.range, lpfModeFromHz(gCfg.lpfHz));
      gSettleSets = SETTLE_SETS;
    }
    return;
  }
  consecutiveErr = 0;

  // 5) Αποδεκατισμός, στατιστικά, πακέτα
  bool toBle = gCfg.streaming && gConnected && gStreamSub;
  bool toWifi = gCfg.streaming && gWifiClient;
  if (!toBle) gBuilder.dropPartial();
  if (!toWifi) gWifiBuilder.dropPartial();
  int16_t out[3], full[3];
  bool any = false;
  for (int i = 0; i < n; i += setSize) {
    inc(gStats.setsIn);
    if (gSettleSets > 0) {   // χρόνος σταθεροποίησης φίλτρων: το δείγμα δεν χρησιμοποιείται
      gSettleSets--;
      continue;
    }
    if (!gDecim.push(&fifo[i], out)) continue;
    inc(gStats.setsOut);
    expandToXYZ(out, gCfg.axes, full);
    gVib.add(full);
    if (toBle || toWifi) emitSet(out, toBle, toWifi);
    gSampleIndex = gSampleIndex + 1;
    any = true;
  }
  if (any) {
    portENTER_CRITICAL(&gMux);
    memcpy(gLatest, full, sizeof(full));
    portEXIT_CRITICAL(&gMux);
  }
  if (gVib.count() >= gCfg.rate) {   // παράθυρο 1 s
    float m[3], r[3], p[3];
    gVib.result(m, r, p);
    portENTER_CRITICAL(&gMux);
    memcpy(gVibMean, m, sizeof(m));
    memcpy(gVibRms, r, sizeof(r));
    memcpy(gVibPeak, p, sizeof(p));
    gVibSeq = gVibSeq + 1;
    portEXIT_CRITICAL(&gMux);
    gVib.reset();
  }
}

void acqTask(void*) {
  for (;;) {
    acqStep();
    vTaskDelay(1);
  }
}

// ===========================================================================
// Αποστολή BLE (task στο core 0)
// ===========================================================================
void txTask(void*) {
  StreamPacket pkt;
  for (;;) {
    if (xQueueReceive(gPktQueue, &pkt, portMAX_DELAY) != pdTRUE) continue;
    if (!gConnected || !gStreamSub) continue;
    bool ok = false;
    for (uint32_t tries = 0; tries < 200 && gConnected; tries++) {
      if (pStreamChar->notify(pkt.data, pkt.len, gConnHandle)) {
        ok = true;
        break;
      }
      inc(gStats.txRetries);   // γεμάτα buffers του BLE: περιμένουμε λίγο
      vTaskDelay(1);
    }
    if (ok) {
      inc(gStats.pktsSent);
      inc(gStats.bytesSent, pkt.len);
    } else {
      inc(gStats.txFails);
    }
  }
}


// ===========================================================================
// Wi-Fi (task στο core 0): Access Point ή Station + διακομιστής TCP
// ===========================================================================
static WiFiClient gTcp;

static void wifiApply(const WifiRequest& r) {
  if (gWifiClient) gTcp.stop();
  gWifiClient = false;
  if (gWifiUp) gTcpServer.end();
  gWifiUp = false;
  strcpy(gWifiIp, "0.0.0.0");
  if (gWifiMode == 1) WiFi.softAPdisconnect(true);
  if (gWifiMode == 2) WiFi.disconnect(true);
  gWifiMode = r.mode;

  // Σημ.: ΔΕΝ καλούμε WiFi.setSleep(false). Με ενεργό BLE το ESP-IDF απαιτεί
  // την προεπιλεγμένη λειτουργία modem sleep για τη συνύπαρξη Wi-Fi/BLE.
  if (r.mode == 1) {
    WiFi.mode(WIFI_AP);
    if (WiFi.softAP(WIFI_AP_SSID, WIFI_AP_PASS)) {
      WiFi.setTxPower(WIFI_TX_POWER);   // μικρότερες αιχμές ρεύματος
      snprintf(gWifiIp, sizeof(gWifiIp), "%s", WiFi.softAPIP().toString().c_str());
      gTcpServer.begin();
      gTcpServer.setNoDelay(true);
      gWifiUp = true;
      Serial.printf("[WiFi] Access Point '%s' (password '%s') at %s, TCP port %d\n",
                    WIFI_AP_SSID, WIFI_AP_PASS, gWifiIp, WIFI_TCP_PORT);
    } else {
      Serial.println("[WiFi] ERROR: could not start the Access Point.");
    }
  } else if (r.mode == 2) {
    WiFi.mode(WIFI_STA);
    WiFi.begin(r.ssid, r.pass);
    WiFi.setTxPower(WIFI_TX_POWER);     // μικρότερες αιχμές ρεύματος
    Serial.printf("[WiFi] Connecting to '%s'...\n", r.ssid);
  } else {
    WiFi.mode(WIFI_OFF);
    Serial.println("[WiFi] Off.");
  }
}

static bool writeFrame(uint8_t type, const uint8_t* data, uint16_t len) {
  uint8_t hdr[3] = {type, (uint8_t)(len & 0xFF), (uint8_t)(len >> 8)};
  if (gTcp.write(hdr, 3) != 3) return false;
  if (len > 0 && gTcp.write(data, len) != len) return false;
  return true;
}

static void dropTcpClient(const char* why) {
  gTcp.stop();
  gWifiClient = false;
  Serial.printf("[WiFi] Client disconnected (%s).\n", why);
}

// Ένα βήμα του task Wi-Fi (καλείται κάθε ~1 ms).
static void wifiStep() {
  static uint8_t  rx[160];
  static uint16_t rxLen = 0;
  static uint32_t lastStatusSeq = 0, staStartMs = 0;
  static bool     staWarned = false;

  // 1) Αλλαγή λειτουργίας από εντολή (ή η προεπιλογή στην εκκίνηση)
  if (gWifiReqPending) {
    WifiRequest r;
    portENTER_CRITICAL(&gMux);
    r = gWifiReq;
    gWifiReqPending = false;
    portEXIT_CRITICAL(&gMux);
    wifiApply(r);
    staStartMs = millis();
    staWarned = false;
    rxLen = 0;
  }

  // 2) Station: αναμονή σύνδεσης / απώλεια σύνδεσης
  if (gWifiMode == 2) {
    bool linked = WiFi.status() == WL_CONNECTED;
    if (!gWifiUp && linked) {
      snprintf(gWifiIp, sizeof(gWifiIp), "%s", WiFi.localIP().toString().c_str());
      gTcpServer.begin();
      gTcpServer.setNoDelay(true);
      gWifiUp = true;
      Serial.printf("[WiFi] Connected, IP %s, TCP port %d\n", gWifiIp, WIFI_TCP_PORT);
    } else if (gWifiUp && !linked) {
      if (gWifiClient) dropTcpClient("network lost");
      gTcpServer.end();
      gWifiUp = false;
      strcpy(gWifiIp, "0.0.0.0");
      staStartMs = millis();
      staWarned = false;
      Serial.println("[WiFi] Network lost - reconnecting...");
    } else if (!gWifiUp && !staWarned && millis() - staStartMs > 15000) {
      staWarned = true;
      Serial.println("[WiFi] Still not connected - check SSID/password (2.4 GHz networks only).");
    }
  }
  if (!gWifiUp) return;

  // 3) Νέος client
  if (!gWifiClient) {
    WiFiClient c = gTcpServer.accept();
    if (c) {
      gTcp = c;
      gTcp.setNoDelay(true);
      rxLen = 0;
      lastStatusSeq = 0;
      WifiPacket old;
      while (xQueueReceive(gWifiQueue, &old, 0) == pdTRUE) {}   // πετάμε παλιά πακέτα
      gWifiClient = true;
      Serial.printf("[WiFi] Client connected from %s\n", gTcp.remoteIP().toString().c_str());
    }
    return;
  }
  if (!gTcp.connected()) {
    dropTcpClient("closed by client");
    return;
  }

  // 4) Εντολές από τον client (frames τύπου 3)
  while (gTcp.available() > 0 && rxLen < sizeof(rx)) {
    int b = gTcp.read();
    if (b < 0) break;
    rx[rxLen++] = (uint8_t)b;
  }
  while (rxLen >= 3) {
    uint16_t len = (uint16_t)(rx[1] | (rx[2] << 8));
    if (len > sizeof(rx) - 3) { rxLen = 0; break; }   // χαλασμένο frame
    if (rxLen < 3 + len) break;
    if (rx[0] == 3 && gCmdQueue) {
      CmdLine cmd;
      uint16_t n = len < sizeof(cmd.text) - 1 ? len : (uint16_t)(sizeof(cmd.text) - 1);
      memcpy(cmd.text, &rx[3], n);
      cmd.text[n] = 0;
      xQueueSend(gCmdQueue, &cmd, 0);
    }
    memmove(rx, rx + 3 + len, rxLen - 3 - len);
    rxLen = (uint16_t)(rxLen - 3 - len);
  }
  if (rxLen >= sizeof(rx)) rxLen = 0;

  // 5) Πακέτα ροής (frames τύπου 1)
  WifiPacket wp;
  for (int k = 0; k < 8 && xQueueReceive(gWifiQueue, &wp, 0) == pdTRUE; k++) {
    if (!writeFrame(1, wp.data, wp.len)) {
      dropTcpClient("write failed");
      return;
    }
    inc(gStats.wifiPktsSent);
    inc(gStats.wifiBytesSent, (uint32_t)wp.len + 3);
  }

  // 6) Κατάσταση (frame τύπου 2), μία φορά το δευτερόλεπτο
  if (gStatusSeq != lastStatusSeq) {
    char st[sizeof(gStatusBuf)];
    portENTER_CRITICAL(&gMux);
    memcpy(st, gStatusBuf, sizeof(st));
    lastStatusSeq = gStatusSeq;
    portEXIT_CRITICAL(&gMux);
    st[sizeof(st) - 1] = 0;
    if (!writeFrame(2, (const uint8_t*)st, (uint16_t)strlen(st))) {
      dropTcpClient("write failed");
    }
  }
}

void wifiTask(void*) {
  for (;;) {
    wifiStep();
    vTaskDelay(1);
  }
}

// ===========================================================================
// Εντολές
// ===========================================================================
static void printHelp() {
  Serial.println("Commands (Serial Monitor or BLE CONTROL characteristic):");
  Serial.println("  help              this list");
  Serial.println("  status            current settings");
  Serial.println("  rate <hz>         output rate per axis: 8000 4000 2000 1000 500");
  Serial.println("  axes <x|y|z|xy|xz|yz|xyz>");
  Serial.println("  range <4|8|16>    measurement range in g");
  Serial.println("  lpf <hz>          sensor low-pass: 2000 1000 500 off");
  Serial.println("  i2c <khz>         I2C clock, e.g. 400 or 800");
  Serial.println("  stream on|off     BLE stream packets");
  Serial.println("  bench <hz>|off    synthetic data (BLE throughput test, no sensor)");
  Serial.println("  legacy on|off     old 10 Hz characteristic (current app)");
  Serial.println("  wifi ap           board creates Wi-Fi '" WIFI_AP_SSID "' (TCP port 3333)");
  Serial.println("  wifi sta <ssid> <password>   join an existing 2.4 GHz network (no spaces)");
  Serial.println("  wifi off");
}

static void printConfig(const StreamConfig& c) {
  char ax[4];
  float kBps = (c.benchRate ? c.benchRate : c.rate) * countAxes(c.axes) * 2 / 1000.0f;
  Serial.printf("Config: rate=%u axes=%s range=+-%ug lpf=%u i2c=%lukHz stream=%d bench=%u legacy=%d "
                "(stream payload ~%.1f kB/s)\n",
                c.rate, axesName(c.axes, ax), rangeG(c.range), c.lpfHz,
                (unsigned long)(c.i2cHz / 1000), c.streaming, c.benchRate, c.legacy, kBps);
}

static bool parseOnOff(const char* s, bool& out) {
  if (!strcmp(s, "on") || !strcmp(s, "1"))  { out = true;  return true; }
  if (!strcmp(s, "off") || !strcmp(s, "0")) { out = false; return true; }
  return false;
}

static void lowerInPlace(char* p) {
  for (; p && *p; p++) *p = (char)tolower((unsigned char)*p);
}

static void printWifi() {
  const char* m = gWifiMode == 1 ? "ap" : (gWifiMode == 2 ? "sta" : "off");
  Serial.printf("WiFi: mode=%s up=%d ip=%s port=%d client=%d\n", m, gWifiUp ? 1 : 0, gWifiIp,
                WIFI_TCP_PORT, gWifiClient ? 1 : 0);
}

static void processCommand(const char* in) {
  char line[128];
  strncpy(line, in, sizeof(line) - 1);
  line[sizeof(line) - 1] = 0;
  char* cmd = strtok(line, " \t\r\n");
  char* arg = strtok(nullptr, " \t\r\n");
  if (!cmd) return;
  lowerInPlace(cmd);
  char argBuf[40] = "";
  if (arg) {
    strncpy(argBuf, arg, sizeof(argBuf) - 1);
    lowerInPlace(argBuf);
  }

  // Wi-Fi: τα SSID/κωδικοί κρατούν πεζά-κεφαλαία
  if (!strcmp(cmd, "wifi")) {
    WifiRequest r;
    portENTER_CRITICAL(&gMux);
    r = gWifiReq;
    portEXIT_CRITICAL(&gMux);
    if (!arg) { printWifi(); return; }
    if (!strcmp(argBuf, "off")) {
      r.mode = 0;
    } else if (!strcmp(argBuf, "ap")) {
      r.mode = 1;
    } else if (!strcmp(argBuf, "sta")) {
      char* ssid = strtok(nullptr, " \t\r\n");
      char* pass = strtok(nullptr, " \t\r\n");
      if (!ssid) { Serial.println("ERROR: usage: wifi sta <ssid> <password>"); return; }
      r.mode = 2;
      strncpy(r.ssid, ssid, sizeof(r.ssid) - 1);
      r.ssid[sizeof(r.ssid) - 1] = 0;
      strncpy(r.pass, pass ? pass : "", sizeof(r.pass) - 1);
      r.pass[sizeof(r.pass) - 1] = 0;
    } else {
      Serial.println("ERROR: usage: wifi ap | wifi sta <ssid> <password> | wifi off");
      return;
    }
    portENTER_CRITICAL(&gMux);
    gWifiReq = r;
    gWifiReqPending = true;
    portEXIT_CRITICAL(&gMux);
    Serial.printf("OK. WiFi -> %s\n", r.mode == 1 ? "ap" : (r.mode == 2 ? "sta" : "off"));
    return;
  }
  arg = arg ? argBuf : nullptr;   // οι υπόλοιπες εντολές συγκρίνουν με πεζά

  StreamConfig req;
  portENTER_CRITICAL(&gMux);
  req = gReq;
  portEXIT_CRITICAL(&gMux);

  bool ok = true;
  if (!strcmp(cmd, "help")) { printHelp(); return; }
  if (!strcmp(cmd, "status")) { printConfig(req); printWifi(); return; }
  if (!arg) { Serial.printf("ERROR: '%s' needs a value - type 'help'\n", cmd); return; }

  if (!strcmp(cmd, "rate")) {
    int r = atoi(arg);
    if (validRate(r)) req.rate = (uint16_t)r; else ok = false;
  } else if (!strcmp(cmd, "axes")) {
    uint8_t m = 0;
    for (const char* p = arg; *p; p++) {
      if (*p == 'x') m |= AXIS_X; else if (*p == 'y') m |= AXIS_Y; else if (*p == 'z') m |= AXIS_Z;
      else { m = 0; break; }
    }
    if (m) req.axes = m; else ok = false;
  } else if (!strcmp(cmd, "range")) {
    int g = atoi(arg);
    if (g == 4) req.range = 0; else if (g == 8) req.range = 1; else if (g == 16) req.range = 2; else ok = false;
  } else if (!strcmp(cmd, "lpf")) {
    int hz = !strcmp(arg, "off") ? 0 : atoi(arg);
    if (hz == 0 || hz == 2000 || hz == 1000 || hz == 500) req.lpfHz = (uint16_t)hz; else ok = false;
  } else if (!strcmp(cmd, "i2c")) {
    int k = atoi(arg);
    if (k >= 100 && k <= 1000) req.i2cHz = (uint32_t)k * 1000; else ok = false;
  } else if (!strcmp(cmd, "stream")) {
    ok = parseOnOff(arg, req.streaming);
  } else if (!strcmp(cmd, "legacy")) {
    ok = parseOnOff(arg, req.legacy);
  } else if (!strcmp(cmd, "bench")) {
    if (!strcmp(arg, "off") || !strcmp(arg, "0")) req.benchRate = 0;
    else {
      int b = atoi(arg);
      if (b >= 100 && b <= 20000) req.benchRate = (uint16_t)b; else ok = false;
    }
  } else {
    Serial.printf("ERROR: unknown command '%s' - type 'help'\n", cmd);
    return;
  }

  if (!ok) {
    Serial.printf("ERROR: invalid value '%s' for '%s' - type 'help'\n", arg, cmd);
    return;
  }
  portENTER_CRITICAL(&gMux);
  gReq = req;
  gReqPending = true;
  portEXIT_CRITICAL(&gMux);
  Serial.print("OK. ");
  printConfig(req);
}

// ===========================================================================
// BLE setup
// ===========================================================================
void setupBLE() {
  NimBLEDevice::init(BLE_DEVICE_NAME);
  NimBLEDevice::setPower(BLE_TX_POWER_DBM);   // μικρότερες αιχμές ρεύματος
  NimBLEDevice::setMTU(BLE_PREFERRED_MTU);

  pServer = NimBLEDevice::createServer();
  pServer->setCallbacks(new ServerCallbacks());

  NimBLEService* pService = pServer->createService(SERVICE_UUID);

  pLegacyChar = pService->createCharacteristic(
      CHAR_UUID_DATA, NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
  uint8_t zeros[12] = {0};
  pLegacyChar->setValue(zeros, sizeof(zeros));

  pStreamChar = pService->createCharacteristic(
      CHAR_UUID_STREAM, NIMBLE_PROPERTY::NOTIFY, STREAM_MAX_PAYLOAD);
  pStreamChar->setCallbacks(&gCharCallbacks);

  pStatusChar = pService->createCharacteristic(
      CHAR_UUID_STATUS, NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY, 512);
  pStatusChar->setCallbacks(&gCharCallbacks);
  pStatusChar->setValue("starting");

  pControlChar = pService->createCharacteristic(
      CHAR_UUID_CONTROL, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR, 128);
  pControlChar->setCallbacks(&gCharCallbacks);

  pAdvertising = NimBLEDevice::getAdvertising();
  // Κύριο πακέτο: flags + όνομα (28 bytes). Scan response: 128-bit UUID.
  // Η setName() πρέπει να κληθεί ΠΡΙΝ από την enableScanResponse().
  pAdvertising->setName(BLE_DEVICE_NAME);
  pAdvertising->enableScanResponse(true);
  NimBLEAdvertisementData scanResponse;
  scanResponse.addServiceUUID(NimBLEUUID(SERVICE_UUID));
  pAdvertising->setScanResponseData(scanResponse);

  if (pAdvertising->start()) {
    Serial.print("[BLE] Advertising as: ");
    Serial.println(BLE_DEVICE_NAME);
  } else {
    Serial.println("[BLE] ERROR: advertising did not start.");
  }
}

// ===========================================================================
// setup / loop
// ===========================================================================
void setup() {
  // Χαμηλότερη συχνότητα CPU: λιγότερη κατανάλωση, ιδίως με μικρές μπαταρίες.
  setCpuFrequencyMhz(CPU_FREQ_MHZ);
  Serial.begin(115200);
  delay(300);
  Serial.println();
  Serial.printf("=== VibrationSensor firmware %s ===\n", FW_VERSION);

  gPktQueue = xQueueCreate(64, sizeof(StreamPacket));
  gCmdQueue = xQueueCreate(8, sizeof(CmdLine));
  gWifiQueue = xQueueCreate(16, sizeof(WifiPacket));

  xTaskCreate(heartbeatTask, "heartbeat", 4096, nullptr, 1, nullptr);

  gStage = "BLE init";
  setupBLE();

  printHelp();
  printConfig(gCfg);

  xTaskCreatePinnedToCore(acqTask, "acq", 8192, nullptr, 5, nullptr, 1);
  xTaskCreatePinnedToCore(txTask, "bletx", 4096, nullptr, 3, nullptr, 0);
  xTaskCreatePinnedToCore(wifiTask, "wifi", 6144, nullptr, 2, nullptr, 0);
}

void loop() {
  static char     serialLine[128];
  static uint8_t  serialLen = 0;
  static uint32_t lastLegacyMs = 0, lastStatsMs = 0;
  static Stats    prev = {};
  static uint32_t prevI2cErr = 0;

  // ---- Εντολές από το Serial Monitor ----
  while (Serial.available() > 0) {
    int ch = Serial.read();
    if (ch == '\n' || ch == '\r') {
      if (serialLen > 0) {
        serialLine[serialLen] = 0;
        processCommand(serialLine);
        serialLen = 0;
      }
    } else if (serialLen < sizeof(serialLine) - 1) {
      serialLine[serialLen++] = (char)ch;
    }
  }

  // ---- Εντολές από το BLE ----
  CmdLine cmd;
  while (gCmdQueue && xQueueReceive(gCmdQueue, &cmd, 0) == pdTRUE) {
    Serial.printf("[cmd] %s\n", cmd.text);
    processCommand(cmd.text);
  }

  uint32_t now = millis();

  // ---- Παλιό χαρακτηριστικό, 10 Hz (για την τωρινή εφαρμογή) ----
  if (now - lastLegacyMs >= 100) {
    lastLegacyMs = now;
    if (gCfg.legacy && gConnected && pLegacyChar) {
      int16_t l[3];
      portENTER_CRITICAL(&gMux);
      memcpy(l, gLatest, sizeof(l));
      portEXIT_CRITICAL(&gMux);
      float v[3] = {l[0] / gLsb, l[1] / gLsb, l[2] / gLsb};
      uint8_t payload[12];
      memcpy(payload, v, sizeof(payload));   // 3 x float32 little-endian
      pLegacyChar->setValue(payload, sizeof(payload));
      pLegacyChar->notify();
    }
  }

  // ---- Στατιστικά ανά δευτερόλεπτο ----
#if STATS_PRINT_INTERVAL_MS > 0
  if (now - lastStatsMs >= STATS_PRINT_INTERVAL_MS) {
    float dt = (now - lastStatsMs) / 1000.0f;
    lastStatsMs = now;
    Stats s;
    s.setsIn = gStats.setsIn;  s.setsOut = gStats.setsOut;  s.pktsQueued = gStats.pktsQueued;
    s.pktsSent = gStats.pktsSent;  s.bytesSent = gStats.bytesSent;  s.qDrops = gStats.qDrops;
    s.txRetries = gStats.txRetries;  s.txFails = gStats.txFails;
    s.fifoOverflows = gStats.fifoOverflows;  s.reinits = gStats.reinits;
    s.wifiPktsQueued = gStats.wifiPktsQueued;  s.wifiPktsSent = gStats.wifiPktsSent;
    s.wifiBytesSent = gStats.wifiBytesSent;  s.wifiQDrops = gStats.wifiQDrops;
    uint32_t i2cErr = accel.errorCount();
    float inRate  = (s.setsIn - prev.setsIn) / dt;
    float outRate = (s.setsOut - prev.setsOut) / dt;
    float pktRate = (s.pktsSent - prev.pktsSent) / dt;
    float kBps    = (s.bytesSent - prev.bytesSent) / dt / 1000.0f;
    uint32_t ovf   = s.fifoOverflows - prev.fifoOverflows;
    uint32_t qdrop = s.qDrops - prev.qDrops;
    uint32_t retry = s.txRetries - prev.txRetries;
    uint32_t fail  = s.txFails - prev.txFails;
    uint32_t ierr  = i2cErr >= prevI2cErr ? i2cErr - prevI2cErr : i2cErr;
    float    wkBps = (s.wifiBytesSent - prev.wifiBytesSent) / dt / 1000.0f;
    uint32_t wdrop = s.wifiQDrops - prev.wifiQDrops;
    prev.setsIn = s.setsIn;  prev.setsOut = s.setsOut;  prev.pktsQueued = s.pktsQueued;
    prev.pktsSent = s.pktsSent;  prev.bytesSent = s.bytesSent;  prev.qDrops = s.qDrops;
    prev.txRetries = s.txRetries;  prev.txFails = s.txFails;
    prev.fifoOverflows = s.fifoOverflows;  prev.reinits = s.reinits;
    prev.wifiPktsQueued = s.wifiPktsQueued;  prev.wifiPktsSent = s.wifiPktsSent;
    prev.wifiBytesSent = s.wifiBytesSent;  prev.wifiQDrops = s.wifiQDrops;
    prevI2cErr = i2cErr;

    char ax[4];
    Serial.printf("[stream] in=%.0f/s out=%.0f/s %s | BLE %.0f pkt/s %.1f kB/s | ovf=%lu qdrop=%lu "
                  "retry=%lu txfail=%lu i2cerr=%lu | %s mtu=%u itvl=%.1fms phy=%uM sub=%d\n",
                  inRate, outRate, axesName(gCfg.axes, ax), pktRate, kBps,
                  (unsigned long)ovf, (unsigned long)qdrop, (unsigned long)retry,
                  (unsigned long)fail, (unsigned long)ierr,
                  gConnected ? "conn" : "adv", gMtu, gConnItvlMs, gPhy, gStreamSub ? 1 : 0);
    if (gWifiMode != 0) {
      Serial.printf("[wifi]   %s ip=%s client=%d | %.1f kB/s qdrop=%lu\n",
                    gWifiMode == 1 ? "AP" : "STA", gWifiIp, gWifiClient ? 1 : 0, wkBps,
                    (unsigned long)wdrop);
    }

    if (gCfg.benchRate == 0 && gRunning) {
      float m[3], r[3], p[3];
      portENTER_CRITICAL(&gMux);
      memcpy(m, gVibMean, sizeof(m));
      memcpy(r, gVibRms, sizeof(r));
      memcpy(p, gVibPeak, sizeof(p));
      portEXIT_CRITICAL(&gMux);
      float k = 1000.0f / gLsb;   // LSB -> mg
      Serial.printf("[vib]    RMS mg X=%.2f Y=%.2f Z=%.2f | peak mg X=%.1f Y=%.1f Z=%.1f | "
                    "mean g X=%+.3f Y=%+.3f Z=%+.3f\n",
                    r[0] * k, r[1] * k, r[2] * k, p[0] * k, p[1] * k, p[2] * k,
                    m[0] / gLsb, m[1] / gLsb, m[2] / gLsb);
    }

    // Κατάσταση για την εφαρμογή (χαρακτηριστικό STATUS και frames Wi-Fi)
    {
      char st[sizeof(gStatusBuf)];
      // Τα πεδία που χρειάζεται η εφαρμογή μπαίνουν ΠΡΩΤΑ: ένα notification
      // χωράει MTU-3 bytes, οπότε αν κοπεί, κόβονται μόνο τα διαγνωστικά.
      const char* wm = gWifiMode == 1 ? "ap" : (gWifiMode == 2 ? "sta" : "off");
      int len = snprintf(st, sizeof(st),
                         "fw=%s rate=%u axes=%s range=%u lsb=%.0f lpf=%u i2c=%lu wifi=%s ip=%s "
                         "tcp=%d stream=%d bench=%u legacy=%d odr=%d in=%.0f out=%.0f pkt=%.0f "
                         "kBps=%.1f wkBps=%.1f ovf=%lu qdrop=%lu wqdrop=%lu retry=%lu txfail=%lu "
                         "i2cerr=%lu addr=0x%02X mtu=%u itvl=%.1f phy=%u",
                         FW_VERSION, gCfg.rate, ax, rangeG(gCfg.range), gLsb, gCfg.lpfHz,
                         (unsigned long)(gCfg.i2cHz / 1000), wm, gWifiIp, gWifiClient ? 1 : 0,
                         gCfg.streaming, gCfg.benchRate, gCfg.legacy, ADXL380_ODR_HZ, inRate,
                         outRate, pktRate, kBps, wkBps, (unsigned long)ovf, (unsigned long)qdrop,
                         (unsigned long)wdrop, (unsigned long)retry, (unsigned long)fail,
                         (unsigned long)ierr, accel.address(), gMtu, gConnItvlMs, gPhy);
      if (len > 0) {
        if (pStatusChar) {
          pStatusChar->setValue((const uint8_t*)st, (size_t)(len < (int)sizeof(st) ? len : (int)sizeof(st) - 1));
          if (gConnected && gStatusSub) pStatusChar->notify();
        }
        portENTER_CRITICAL(&gMux);
        memcpy(gStatusBuf, st, sizeof(gStatusBuf));
        gStatusSeq = gStatusSeq + 1;
        portEXIT_CRITICAL(&gMux);
      }
    }
  }
#endif

  delay(5);
}
