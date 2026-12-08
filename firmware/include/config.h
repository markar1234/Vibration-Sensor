#pragma once

/* =========================================================
 *  config.h – Ρυθμίσεις ακίδων (pins) και παραμέτρων
 *
 *  Pin mapping επιβεβαιωμένο από το σχηματικό του MCU (έκδοση 5/9).
 *  Οι ρυθμίσεις ροής εδώ είναι οι ΠΡΟΕΠΙΛΟΓΕΣ στην εκκίνηση· όλες
 *  αλλάζουν και εν λειτουργία με εντολές (Serial Monitor ή BLE), βλ.
 *  την εντολή "help".
 * ========================================================= */

#define FW_VERSION    "3.1"

// ---- Σύνδεση I2C προς τον ADXL380 ----
#define PIN_I2C_SDA   8
#define PIN_I2C_SCL   9

// Διεύθυνση I2C του ADXL380 (datasheet, Table 20):
//   ASEL0/ASEL1 = Low/Low -> 0x1D, High/Low -> 0x53, Low/High -> 0x54, High/High -> 0x55.
// Με τις R_ASEL0 και R_ASEL1 στο GND η σωστή είναι η 0x1D. Αν ο αισθητήρας
// δεν απαντά εκεί, το firmware δοκιμάζει αυτόματα και τις άλλες τρεις.
#define ADXL380_I2C_ADDRESS   0x1D

// Interrupt pins του ADXL380 (δεν χρησιμοποιούνται ακόμα: διαβάζουμε το
// FIFO με polling κάθε 1 ms). INT0 -> GPIO1, INT1 -> GPIO2.
#define PIN_ACC_INT0   1
#define PIN_ACC_INT1   2

// ---- Ροή υψηλού ρυθμού: προεπιλογές ----
// Ο αισθητήρας δειγματοληπτεί στα 8 kHz (λειτουργία HP). Το ESP32 κάνει
// αποδεκατισμό (μέσο όρο) στον ρυθμό εξόδου. Με LPF 1 kHz και έξοδο 4 kS/s
// το χρήσιμο εύρος ζώνης είναι ~1 kHz (ζώνη 10-1000 Hz του ISO 10816).
#define STREAM_DEFAULT_RATE    2000     // δείγματα/s ανά άξονα: 8000, 4000, 2000, 1000, 500
#define STREAM_DEFAULT_AXES    0x07     // X=1, Y=2, Z=4  (0x07 = XYZ)
#define STREAM_DEFAULT_RANGE   0        // 0 = ±4 g, 1 = ±8 g, 2 = ±16 g
#define STREAM_DEFAULT_LPF_HZ  1000     // 0 (χωρίς), 2000, 1000, 500
// 3 άξονες στα 8 kHz χρειάζονται ~48 kB/s από το I2C: στα 400 kHz δεν
// χωράνε, άρα ξεκινάμε στα 800 kHz. Αν βγαίνουν σφάλματα I2C, δοκίμασε
// "i2c 400" μαζί με λιγότερους άξονες (π.χ. "axes xz").
#define STREAM_DEFAULT_I2C_HZ  800000

// Κάθε πόσα ms τυπώνονται στατιστικά στο Serial Monitor (0 = ποτέ).
#define STATS_PRINT_INTERVAL_MS   1000

// ---- BLE ----
// Το "VibrationSensor" στο όνομα ταιριάζει με τον έλεγχο isKnownSensor στο
// scan_page.dart. ΜΕΓΙΣΤΟ 26 χαρακτήρες (χωράει στο κύριο advertising πακέτο).
#define BLE_DEVICE_NAME  "VibrationSensor-ESP32S3"
static_assert(sizeof(BLE_DEVICE_NAME) - 1 <= 26,
              "Το BLE_DEVICE_NAME ξεπερνά τους 26 χαρακτήρες και δεν χωράει στο advertising πακέτο");

#define BLE_PREFERRED_MTU   247

// Service και παλιό χαρακτηριστικό (12 bytes, 3 x float32, 10 Hz): ίδια με
// το ble_constants.dart, ώστε η τωρινή εφαρμογή να συνεχίσει να δουλεύει.
#define SERVICE_UUID       "7a8928c7-9093-47c5-83af-203b7dee05a0"
#define CHAR_UUID_DATA     "62be0032-cd32-4d04-a70d-a98fed216d70"

// Νέα χαρακτηριστικά (ίδιο service):
//  STREAM  : notify, πακέτα υψηλού ρυθμού (μορφή: βλ. stream.h)
//  STATUS  : read/notify, κείμενο "κλειδί=τιμή" με ρυθμίσεις και στατιστικά (1 Hz)
//  CONTROL : write, εντολές κειμένου (ίδιες με του Serial Monitor)
#define CHAR_UUID_STREAM   "ebe3cd46-c713-4ceb-98d9-52dcfd2a3f9c"
#define CHAR_UUID_STATUS   "12440fa0-76c1-48ad-b1b9-ce562d5c0b7a"
#define CHAR_UUID_CONTROL  "ff2f7a8f-cac7-4ab9-9a97-5f96beb3832b"

// ---- Wi-Fi ----
// Η ίδια ροή (ίδια μορφή πακέτων με το BLE) στέλνεται και μέσω TCP, όταν
// υπάρχει συνδεδεμένος client. Frames TCP: [τύπος u8][μήκος u16 LE][δεδομένα]
//   τύπος 1 = πακέτο ροής (μορφή stream.h), 2 = κατάσταση (κείμενο, 1 Hz),
//   τύπος 3 = εντολή (κείμενο, από τον client προς την πλακέτα).
// Λειτουργίες: 0 = κλειστό, 1 = Access Point (η πλακέτα φτιάχνει δικό της
// δίκτυο), 2 = Station (συνδέεται σε υπάρχον δίκτυο, π.χ. hotspot κινητού).
// Αλλάζει και εν λειτουργία: "wifi ap", "wifi sta <ssid> <κωδικός>", "wifi off".
#define WIFI_DEFAULT_MODE   0
#define WIFI_AP_SSID        "VibrationSensor"
#define WIFI_AP_PASS        "vibration123"      // τουλάχιστον 8 χαρακτήρες (WPA2)
#define WIFI_STA_SSID       ""                  // για WIFI_DEFAULT_MODE = 2
#define WIFI_STA_PASS       ""
#define WIFI_TCP_PORT       3333

// Ισχύς εκπομπής Wi-Fi. Στη μέγιστη ισχύ (~20 dBm) το ESP32 τραβάει αιχμές
// ρεύματος ~300+ mA, που μπορεί να «ρίξουν» την τροφοδοσία από τη μπαταρία
// (επανεκκινήσεις, σφύριγμα από το πηνίο/πυκνωτές του τροφοδοτικού).
// Τα 8,5 dBm μειώνουν πολύ τις αιχμές και αρκούν για ένα δωμάτιο/εργαστήριο.
#define WIFI_TX_POWER       WIFI_POWER_8_5dBm


// ---- Κατανάλωση (έκδοση 3.1) ----
// Μικρές μπαταρίες (150–250 mAh) δεν δίνουν εύκολα τις αιχμές ρεύματος του
// ραδιοπομπού. Οι παρακάτω ρυθμίσεις μειώνουν τις αιχμές και τη μέση κατανάλωση.
#define CPU_FREQ_MHZ        80     // 240 = μέγιστη ταχύτητα· 80 αρκεί για I2C, BLE και Wi-Fi
#define BLE_TX_POWER_DBM    0      // ισχύς εκπομπής BLE (dBm)· αρκεί για μερικά μέτρα
#define BLE_CONN_ITVL_MIN   12     // 15 ms (μονάδες 1,25 ms): λιγότερες αφυπνίσεις του ραδιοπομπού
#define BLE_CONN_ITVL_MAX   24     // 30 ms
